// SPDX-License-Identifier: GPL-2.0
/*
 * Test module, never shipped: a pretend IPU3 with the Surface Pro 5's two cameras, so that the camera bridge
 * (kernel/ipu6-loopback.c) can be run against a real media graph, sub-devices and a multi-planar capture queue
 * in a virtual machine (tools/test_ipu3_bridge_qemu.py). Names, links, controls, modes and format rules follow
 * drivers/media/pci/intel/ipu3/ipu3-cio2.c and drivers/media/i2c/{ov5693,ov8865,dw9719}.c.
 *
 * The scene is a page of vertical bars, red on the left, green in the middle, blue on the right, white in a band
 * at the top. Its brightness follows exposure and gain, its contrast the distance of the lens from FOCUS. The
 * rear sensor delivers the bottom row first; both report a rotation of 180 degrees, as the firmware of the real ones
 * does although it is wrong (docs/surface-pro-5.md).
 */
#include <linux/delay.h>
#include <linux/kthread.h>
#include <linux/module.h>
#include <linux/platform_device.h>
#include <linux/vmalloc.h>
#include <media/media-device.h>
#include <media/v4l2-ctrls.h>
#include <media/v4l2-device.h>
#include <media/v4l2-event.h>
#include <media/v4l2-ioctl.h>
#include <media/v4l2-subdev.h>
#include <media/videobuf2-v4l2.h>
#include <media/videobuf2-vmalloc.h>

#define FOCUS 700
#define BLACK 64

static int light = 60;
module_param(light, int, 0644);
MODULE_PARM_DESC(light, "scene brightness: raw units in a full 30 fps exposure at 1x gain");
static int streams;
module_param(streams, int, 0444);
static int frames;
module_param(frames, int, 0444);

struct fake_mode {
	u32 width, height, lines;
};

struct fake_sensor {
	struct v4l2_subdev sd;
	struct media_pad pad;
	struct v4l2_ctrl_handler ctrls;
	struct v4l2_ctrl *exposure, *again, *dgain, *vblank, *focus;
	struct v4l2_subdev lens;
	struct v4l2_ctrl_handler lens_ctrls;
	int lens_open;
	const struct fake_mode *modes, *mode;
	int num_modes, line_rate, unity;
	bool rear;
};

struct fake_queue {
	struct video_device vdev;
	struct media_pad vpad;
	struct v4l2_subdev csi;
	struct media_pad pads[2];
	struct v4l2_mbus_framefmt csi_format;
	struct v4l2_pix_format_mplane format;
	struct vb2_queue vbq;
	struct mutex lock;
	spinlock_t slock;
	struct list_head bufs;
	struct task_struct *thread;
	struct fake_sensor *sensor;
	u8 *image;
	u32 sequence;
};

struct fake_buffer {
	struct vb2_v4l2_buffer vb;
	struct list_head list;
};

static struct fake {
	struct media_device mdev;
	struct v4l2_device v4l2_dev;
	struct fake_queue q[2];
	struct fake_sensor s[2];
} fake;

/* ov5693.c: any 1x or 2x binning of 2592x1944; __ov5693_calc_vts gives 60 fps for the small one. */
static const struct fake_mode front_modes[] = { { 2592, 1944, 2078 }, { 1296, 972, 1038 } };
/* ov8865_modes[] */
static const struct fake_mode rear_modes[] = { { 3264, 2448, 2470 }, { 3264, 1836, 2470 }, { 1632, 1224, 1248 }, { 800, 600, 640 } };

static int fake_s_ctrl(struct v4l2_ctrl *ctrl)
{
	struct fake_sensor *s = container_of(ctrl->handler, struct fake_sensor, ctrls);

	if (ctrl->id == V4L2_CID_VBLANK) {
		int max = s->mode->height + ctrl->val - 8;

		__v4l2_ctrl_modify_range(s->exposure, s->exposure->minimum, max, 1, min(s->exposure->val, max));
	}
	return 0;
}

static const struct v4l2_ctrl_ops fake_ctrl_ops = { .s_ctrl = fake_s_ctrl };

static int fake_sensor_get_fmt(struct v4l2_subdev *sd, struct v4l2_subdev_state *state, struct v4l2_subdev_format *f)
{
	struct fake_sensor *s = container_of(sd, struct fake_sensor, sd);

	memset(&f->format, 0, sizeof(f->format));
	f->format.width = s->mode->width;
	f->format.height = s->mode->height;
	f->format.code = MEDIA_BUS_FMT_SBGGR10_1X10;
	f->format.field = V4L2_FIELD_NONE;
	return 0;
}

static int fake_sensor_set_fmt(struct v4l2_subdev *sd, struct v4l2_subdev_state *state, struct v4l2_subdev_format *f)
{
	struct fake_sensor *s = container_of(sd, struct fake_sensor, sd);
	const struct fake_mode *m = v4l2_find_nearest_size(s->modes, s->num_modes, width, height,
							   f->format.width, f->format.height);
	if (f->which == V4L2_SUBDEV_FORMAT_ACTIVE) {
		s->mode = m;
		v4l2_ctrl_modify_range(s->vblank, 4, 65535 - m->height, 1, m->lines - m->height);
		if (!s->rear)	/* only ov5693.c also sets it */
			v4l2_ctrl_s_ctrl(s->vblank, m->lines - m->height);
		v4l2_ctrl_modify_range(s->exposure, s->exposure->minimum, m->lines - 8, 1,
				       min(s->exposure->val, (s32)m->lines - 8));
	}
	return fake_sensor_get_fmt(sd, state, f);
}

static const struct v4l2_subdev_pad_ops fake_sensor_pad_ops = {
	.get_fmt = fake_sensor_get_fmt, .set_fmt = fake_sensor_set_fmt,
};
static const struct v4l2_subdev_ops fake_sensor_ops = { .pad = &fake_sensor_pad_ops };

static int fake_lens_open(struct v4l2_subdev *sd, struct v4l2_subdev_fh *fh)
{
	container_of(sd, struct fake_sensor, lens)->lens_open++;
	return 0;
}

static int fake_lens_close(struct v4l2_subdev *sd, struct v4l2_subdev_fh *fh)
{
	container_of(sd, struct fake_sensor, lens)->lens_open--;
	return 0;
}

static const struct v4l2_subdev_internal_ops fake_lens_internal = { .open = fake_lens_open, .close = fake_lens_close };
static const struct v4l2_subdev_ops fake_lens_ops = {};

/* Receiver sub-device: as cio2_subdev_{get,set}_fmt. */
static int fake_csi_get_fmt(struct v4l2_subdev *sd, struct v4l2_subdev_state *state, struct v4l2_subdev_format *f)
{
	f->format = container_of(sd, struct fake_queue, csi)->csi_format;
	return 0;
}

static int fake_csi_set_fmt(struct v4l2_subdev *sd, struct v4l2_subdev_state *state, struct v4l2_subdev_format *f)
{
	struct fake_queue *q = container_of(sd, struct fake_queue, csi);

	if (f->pad == 1)
		return fake_csi_get_fmt(sd, state, f);
	if (f->format.code != MEDIA_BUS_FMT_SBGGR10_1X10 && f->format.code != MEDIA_BUS_FMT_SRGGB10_1X10 &&
	    f->format.code != MEDIA_BUS_FMT_SGBRG10_1X10)
		f->format.code = MEDIA_BUS_FMT_SGRBG10_1X10;
	f->format.width = min(f->format.width, 4224U);
	f->format.height = min(f->format.height, 3136U);
	f->format.field = V4L2_FIELD_NONE;
	q->csi_format = f->format;
	return 0;
}

static const struct v4l2_subdev_pad_ops fake_csi_pad_ops = { .get_fmt = fake_csi_get_fmt, .set_fmt = fake_csi_set_fmt };
static const struct v4l2_subdev_ops fake_csi_ops = { .pad = &fake_csi_pad_ops };

/* One frame in the IPU3 packing: 25 pixels of 10 bits in 32 bytes. */
static void fake_render(struct fake_queue *q, int exposure, int again, int dgain, int focus, int bright)
{
	struct fake_sensor *s = q->sensor;
	u32 w = q->format.width, h = q->format.height, stride = q->format.plane_fmt[0].bytesperline;
	long level = (long)bright * exposure / (s->rear ? 1240 : 2071) * again / s->unity * dgain / 1024;
	int blur = s->rear ? abs(focus - FOCUS) : 0;
	u8 *kinds = NULL;

	/* Two kinds of row (even: blue/green, odd: green/red) for the page and for its white band. */
	for (u32 kind = 0; kind < 4; kind++) {
		u8 *row = q->image + (size_t)kind * stride;

		memset(row, 0, stride);
		for (u32 x = 0; x < w; x++) {
			u32 part = x * 3 / w;	/* 0 red, 1 green, 2 blue */
			int colour = kind & 1 ? (x & 1 ? 0 : 1) : (x & 1 ? 1 : 2);
			long v = level;
			u8 *at = row + x / 25 * 32 + x % 25 * 10 / 8;
			u32 shift = x % 25 * 10 % 8;

			if (!(kind & 2) && colour != part)
				v /= 4;
			if ((x / 6) & 1)	/* bars, washed out as the lens moves away */
				v -= v * 3 / 4 * 40 / (40 + blur);
			v = clamp(v + BLACK, 0L, 1023L);
			at[0] |= v << shift;
			at[1] |= v >> (8 - shift);
		}
	}
	kinds = q->image + 4 * stride;
	for (u32 y = 0; y < h; y++) {
		u32 sy = s->rear ? h - 1 - y : y;

		kinds[y] = (y & 1) | (sy < h / 4 ? 2 : 0);
	}
}

static void fake_buf_queue(struct vb2_buffer *vb);

static int fake_thread(void *data)
{
	struct fake_queue *q = data;
	struct fake_sensor *s = q->sensor;
	int now[5] = { 0 }, next[5] = { 0 }, last[5] = { 0 };

	while (!kthread_should_stop()) {
		/* A setting shows in the frame after the next one, as with the real sensors. */
		int set[5] = { s->exposure->val, s->again->val, s->dgain ? s->dgain->val : 1024,
			       s->rear && s->lens_open ? s->focus->val : 0, light };
		u32 stride = q->format.plane_fmt[0].bytesperline;
		struct fake_buffer *b = NULL;
		unsigned long flags;

		msleep(max(1, (int)((s->mode->height + s->vblank->val) * 1000 / s->line_rate)));
		memcpy(now, next, sizeof(now));
		memcpy(next, set, sizeof(now));
		if (now[4] && memcmp(now, last, sizeof(now))) {
			fake_render(q, now[0], now[1], now[2], now[3], now[4]);
			memcpy(last, now, sizeof(now));
		}
		spin_lock_irqsave(&q->slock, flags);
		if (!list_empty(&q->bufs)) {
			b = list_first_entry(&q->bufs, struct fake_buffer, list);
			list_del(&b->list);
		}
		spin_unlock_irqrestore(&q->slock, flags);
		q->sequence++;
		if (!b || !now[4]) {	/* two frames of start-up */
			if (b)
				fake_buf_queue(&b->vb.vb2_buf);
			continue;
		}
		u8 *out = vb2_plane_vaddr(&b->vb.vb2_buf, 0), *kinds = q->image + 4 * stride;

		for (u32 y = 0; y < q->format.height; y++)
			memcpy(out + (size_t)y * stride, q->image + (size_t)kinds[y] * stride, stride);
		b->vb.vb2_buf.timestamp = ktime_get_ns();
		b->vb.field = V4L2_FIELD_NONE;
		b->vb.sequence = q->sequence;
		vb2_buffer_done(&b->vb.vb2_buf, VB2_BUF_STATE_DONE);
		frames++;
	}
	return 0;
}

static int fake_queue_setup(struct vb2_queue *vq, unsigned int *bufs, unsigned int *planes, unsigned int sizes[],
			    struct device *devs[])
{
	struct fake_queue *q = vb2_get_drv_priv(vq);

	if (*planes)
		return sizes[0] < q->format.plane_fmt[0].sizeimage ? -EINVAL : 0;
	*planes = 1;
	sizes[0] = q->format.plane_fmt[0].sizeimage;
	return 0;
}

static void fake_buf_queue(struct vb2_buffer *vb)
{
	struct fake_queue *q = vb2_get_drv_priv(vb->vb2_queue);
	struct fake_buffer *b = container_of(to_vb2_v4l2_buffer(vb), struct fake_buffer, vb);
	unsigned long flags;

	vb2_set_plane_payload(vb, 0, q->format.plane_fmt[0].sizeimage);
	spin_lock_irqsave(&q->slock, flags);
	list_add_tail(&b->list, &q->bufs);
	spin_unlock_irqrestore(&q->slock, flags);
}

static void fake_return(struct fake_queue *q, enum vb2_buffer_state state)
{
	struct fake_buffer *b, *n;

	list_for_each_entry_safe(b, n, &q->bufs, list) {
		list_del(&b->list);
		vb2_buffer_done(&b->vb.vb2_buf, state);
	}
}

static int fake_start(struct vb2_queue *vq, unsigned int count)
{
	struct fake_queue *q = vb2_get_drv_priv(vq);
	struct fake_sensor *s = q->sensor;
	struct media_link *link = media_entity_find_link(&s->pad, &q->pads[0]);
	int ret = -EPIPE;

	/* What the real driver's link validation refuses. */
	if (!link || !(link->flags & MEDIA_LNK_FL_ENABLED)) {
		pr_err("fake-ipu3: STREAMON with the sensor link off\n");
		goto fail;
	}
	if (q->csi_format.width != s->mode->width || q->csi_format.height != s->mode->height ||
	    q->csi_format.code != MEDIA_BUS_FMT_SBGGR10_1X10 || q->format.width != s->mode->width ||
	    q->format.height != s->mode->height || q->format.pixelformat != V4L2_PIX_FMT_IPU3_SBGGR10) {
		pr_err("fake-ipu3: STREAMON with formats that do not match\n");
		goto fail;
	}
	ret = -ENOMEM;
	q->image = vzalloc((size_t)q->format.plane_fmt[0].bytesperline * 4 + q->format.height);
	if (!q->image)
		goto fail;
	q->sequence = 0;
	q->thread = kthread_run(fake_thread, q, "fake-ipu3");
	if (IS_ERR(q->thread)) {
		ret = PTR_ERR(q->thread);
		goto fail;
	}
	streams++;
	pr_info("fake-ipu3: %s stream on\n", s->sd.name);
	return 0;
fail:
	fake_return(q, VB2_BUF_STATE_QUEUED);
	return ret;
}

static void fake_stop(struct vb2_queue *vq)
{
	struct fake_queue *q = vb2_get_drv_priv(vq);

	kthread_stop(q->thread);
	vfree(q->image);
	q->image = NULL;
	fake_return(q, VB2_BUF_STATE_ERROR);
	streams--;
	pr_info("fake-ipu3: %s stream off, lens %s\n", q->sensor->sd.name, q->sensor->lens_open ? "on" : "off");
}

static const struct vb2_ops fake_vb2_ops = {
	.queue_setup = fake_queue_setup, .buf_queue = fake_buf_queue,
	.start_streaming = fake_start, .stop_streaming = fake_stop,
};

static int fake_querycap(struct file *file, void *fh, struct v4l2_capability *cap)
{
	strscpy(cap->driver, "ipu3-cio2", sizeof(cap->driver));
	strscpy(cap->card, "Intel IPU3 CIO2", sizeof(cap->card));
	return 0;
}

static int fake_enum_fmt(struct file *file, void *fh, struct v4l2_fmtdesc *f)
{
	if (f->index)
		return -EINVAL;
	f->pixelformat = V4L2_PIX_FMT_IPU3_SBGGR10;
	return 0;
}

static int fake_g_fmt(struct file *file, void *fh, struct v4l2_format *f)
{
	f->fmt.pix_mp = ((struct fake_queue *)video_drvdata(file))->format;
	return 0;
}

static int fake_try_fmt(struct file *file, void *fh, struct v4l2_format *f)
{
	struct v4l2_pix_format_mplane *p = &f->fmt.pix_mp;

	p->width = min(p->width, 4224U);
	p->height = min(p->height, 3136U);
	p->num_planes = 1;
	if (p->pixelformat != V4L2_PIX_FMT_IPU3_SBGGR10)
		p->pixelformat = V4L2_PIX_FMT_IPU3_SGRBG10;
	p->colorspace = V4L2_COLORSPACE_RAW;
	p->field = V4L2_FIELD_NONE;
	p->plane_fmt[0].bytesperline = DIV_ROUND_UP(p->width, 50) * 64;
	p->plane_fmt[0].sizeimage = p->plane_fmt[0].bytesperline * p->height;
	return 0;
}

static int fake_s_fmt(struct file *file, void *fh, struct v4l2_format *f)
{
	fake_try_fmt(file, fh, f);
	((struct fake_queue *)video_drvdata(file))->format = f->fmt.pix_mp;
	return 0;
}

static const struct v4l2_file_operations fake_fops = {
	.owner = THIS_MODULE, .unlocked_ioctl = video_ioctl2, .open = v4l2_fh_open, .release = vb2_fop_release,
	.poll = vb2_fop_poll, .mmap = vb2_fop_mmap,
};

static const struct v4l2_ioctl_ops fake_ioctl_ops = {
	.vidioc_querycap = fake_querycap, .vidioc_enum_fmt_vid_cap = fake_enum_fmt,
	.vidioc_g_fmt_vid_cap_mplane = fake_g_fmt, .vidioc_s_fmt_vid_cap_mplane = fake_s_fmt,
	.vidioc_try_fmt_vid_cap_mplane = fake_try_fmt,
	.vidioc_reqbufs = vb2_ioctl_reqbufs, .vidioc_querybuf = vb2_ioctl_querybuf, .vidioc_qbuf = vb2_ioctl_qbuf,
	.vidioc_dqbuf = vb2_ioctl_dqbuf, .vidioc_streamon = vb2_ioctl_streamon, .vidioc_streamoff = vb2_ioctl_streamoff,
};

static int fake_add_sensor(struct fake_sensor *s, bool rear)
{
	int ret;

	s->rear = rear;
	s->modes = rear ? rear_modes : front_modes;
	s->num_modes = rear ? ARRAY_SIZE(rear_modes) : ARRAY_SIZE(front_modes);
	s->mode = &s->modes[0];
	s->line_rate = rear ? 1248 * 30 : 62380;
	s->unity = rear ? 128 : 16;
	v4l2_subdev_init(&s->sd, &fake_sensor_ops);
	s->sd.owner = THIS_MODULE;
	s->sd.flags = V4L2_SUBDEV_FL_HAS_DEVNODE;
	s->sd.entity.function = MEDIA_ENT_F_CAM_SENSOR;
	strscpy(s->sd.name, rear ? "ov8865 2-0010" : "ov5693 3-0036", sizeof(s->sd.name));
	v4l2_ctrl_handler_init(&s->ctrls, 8);
	s->exposure = v4l2_ctrl_new_std(&s->ctrls, &fake_ctrl_ops, V4L2_CID_EXPOSURE, rear ? 2 : 1, 65535, 1, 32);
	s->again = rear ? v4l2_ctrl_new_std(&s->ctrls, &fake_ctrl_ops, V4L2_CID_ANALOGUE_GAIN, 128, 2048, 128, 128) :
			  v4l2_ctrl_new_std(&s->ctrls, &fake_ctrl_ops, V4L2_CID_ANALOGUE_GAIN, 1, 127, 1, 8);
	if (!rear)
		s->dgain = v4l2_ctrl_new_std(&s->ctrls, &fake_ctrl_ops, V4L2_CID_DIGITAL_GAIN, 1, 4095, 1, 1024);
	s->vblank = v4l2_ctrl_new_std(&s->ctrls, &fake_ctrl_ops, V4L2_CID_VBLANK, 4, 65535 - s->mode->height, 1,
				      s->mode->lines - s->mode->height);
	v4l2_ctrl_new_std(&s->ctrls, &fake_ctrl_ops, V4L2_CID_CAMERA_SENSOR_ROTATION, 180, 180, 1, 180);
	if (s->ctrls.error)
		return s->ctrls.error;
	s->sd.ctrl_handler = &s->ctrls;
	s->pad.flags = MEDIA_PAD_FL_SOURCE;
	ret = media_entity_pads_init(&s->sd.entity, 1, &s->pad) ?: v4l2_device_register_subdev(&fake.v4l2_dev, &s->sd);
	if (ret || !rear)
		return ret;
	v4l2_subdev_init(&s->lens, &fake_lens_ops);
	s->lens.owner = THIS_MODULE;
	s->lens.flags = V4L2_SUBDEV_FL_HAS_DEVNODE;
	s->lens.internal_ops = &fake_lens_internal;
	s->lens.entity.function = MEDIA_ENT_F_LENS;
	strscpy(s->lens.name, "dw9719 2-000c", sizeof(s->lens.name));
	v4l2_ctrl_handler_init(&s->lens_ctrls, 1);
	s->focus = v4l2_ctrl_new_std(&s->lens_ctrls, NULL, V4L2_CID_FOCUS_ABSOLUTE, 0, 1023, 1, 0);
	if (s->lens_ctrls.error)
		return s->lens_ctrls.error;
	s->lens.ctrl_handler = &s->lens_ctrls;
	ret = media_entity_pads_init(&s->lens.entity, 0, NULL) ?: v4l2_device_register_subdev(&fake.v4l2_dev, &s->lens);
	if (ret)
		return ret;
	return PTR_ERR_OR_ZERO(media_create_ancillary_link(&s->sd.entity, &s->lens.entity));
}

static int fake_add_queue(struct fake_queue *q, int n, struct fake_sensor *s)
{
	struct v4l2_format f = { .fmt.pix_mp = { .width = 1936, .height = 1096 } };
	int ret;

	q->sensor = s;
	mutex_init(&q->lock);
	spin_lock_init(&q->slock);
	INIT_LIST_HEAD(&q->bufs);
	fake_try_fmt(NULL, NULL, &f);
	q->format = f.fmt.pix_mp;
	q->csi_format = (struct v4l2_mbus_framefmt){ .width = 1936, .height = 1096, .code = MEDIA_BUS_FMT_SGRBG10_1X10,
						     .field = V4L2_FIELD_NONE };
	v4l2_subdev_init(&q->csi, &fake_csi_ops);
	q->csi.owner = THIS_MODULE;
	q->csi.flags = V4L2_SUBDEV_FL_HAS_DEVNODE;
	q->csi.entity.function = MEDIA_ENT_F_VID_IF_BRIDGE;
	snprintf(q->csi.name, sizeof(q->csi.name), "ipu3-csi2 %d", n);
	q->pads[0].flags = MEDIA_PAD_FL_SINK;
	q->pads[1].flags = MEDIA_PAD_FL_SOURCE;
	q->vpad.flags = MEDIA_PAD_FL_SINK;
	ret = media_entity_pads_init(&q->csi.entity, 2, q->pads) ?: v4l2_device_register_subdev(&fake.v4l2_dev, &q->csi) ?:
	      media_entity_pads_init(&q->vdev.entity, 1, &q->vpad);
	if (ret)
		return ret;
	q->vbq.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
	q->vbq.io_modes = VB2_MMAP;
	q->vbq.ops = &fake_vb2_ops;
	q->vbq.mem_ops = &vb2_vmalloc_memops;
	q->vbq.buf_struct_size = sizeof(struct fake_buffer);
	q->vbq.timestamp_flags = V4L2_BUF_FLAG_TIMESTAMP_MONOTONIC;
	q->vbq.min_queued_buffers = 1;
	q->vbq.drv_priv = q;
	q->vbq.lock = &q->lock;
	ret = vb2_queue_init(&q->vbq);
	if (ret)
		return ret;
	snprintf(q->vdev.name, sizeof(q->vdev.name), "ipu3-cio2 %d", n);
	q->vdev.release = video_device_release_empty;
	q->vdev.fops = &fake_fops;
	q->vdev.ioctl_ops = &fake_ioctl_ops;
	q->vdev.lock = &q->lock;
	q->vdev.v4l2_dev = &fake.v4l2_dev;
	q->vdev.queue = &q->vbq;
	q->vdev.device_caps = V4L2_CAP_VIDEO_CAPTURE_MPLANE | V4L2_CAP_STREAMING;
	video_set_drvdata(&q->vdev, q);
	return video_register_device(&q->vdev, VFL_TYPE_VIDEO, -1) ?:
	       media_create_pad_link(&q->csi.entity, 1, &q->vdev.entity, 0, MEDIA_LNK_FL_ENABLED | MEDIA_LNK_FL_IMMUTABLE) ?:
	       media_create_pad_link(&s->sd.entity, 0, &q->csi.entity, 0, 0);
}

static int fake_probe(struct platform_device *pdev)
{
	int ret;

	fake.mdev.dev = &pdev->dev;
	strscpy(fake.mdev.model, "Intel IPU3 CIO2", sizeof(fake.mdev.model));
	strscpy(fake.mdev.driver_name, "ipu3-cio2", sizeof(fake.mdev.driver_name));
	media_device_init(&fake.mdev);
	fake.v4l2_dev.mdev = &fake.mdev;
	ret = media_device_register(&fake.mdev) ?: v4l2_device_register(&pdev->dev, &fake.v4l2_dev) ?:
	      fake_add_sensor(&fake.s[0], true) ?: fake_add_sensor(&fake.s[1], false) ?:
	      fake_add_queue(&fake.q[0], 0, &fake.s[0]) ?: fake_add_queue(&fake.q[1], 1, &fake.s[1]) ?:
	      v4l2_device_register_subdev_nodes(&fake.v4l2_dev);
	pr_info("fake-ipu3: ready (%d)\n", ret);
	return ret;	/* a failure leaves things registered: this only ever runs in a throw-away machine */
}

static struct platform_driver fake_driver = { .probe = fake_probe, .driver.name = "fake-ipu3" };

static int __init fake_init(void)
{
	int ret = platform_driver_register(&fake_driver);

	return ret ?: PTR_ERR_OR_ZERO(platform_device_register_simple("fake-ipu3", -1, NULL, 0));
}
module_init(fake_init);

MODULE_DESCRIPTION("Pretend IPU3 with two cameras, for tests");
MODULE_LICENSE("GPL");
