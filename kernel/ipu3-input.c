/*
 * Input side of the camera bridge (ipu6-loopback.c includes this file) for Intel's IPU3, the camera
 * receiver of 6th to 8th generation Core tablets such as the Surface Pro 5. Differences to the IPU6:
 *  - media graph: "<sensor> <bus>" -> "ipu3-csi2 N" -> "ipu3-cio2 N". The second link is fixed; the
 *    first one exists but is off until somebody enables it.
 *  - the capture queue is multi-planar with one plane;
 *  - frames are packed: 25 pixels of 10 bits, least significant bit first, in 32 bytes (the last 6 bits
 *    are unused), rows padded to 64 bytes. ipu3_unpack() turns that into the 16-bit samples the rest of
 *    the bridge works on;
 *  - the sensor drivers start in their largest mode. The profile picks the 2x2 binned one, which still
 *    covers the 1280x720 output and has a quarter of the data.
 * The IPU3's own image processor (ipu3-imgu) is not used.
 */
#define IPU3_DRIVER "ipu3-cio2"
#define IPU3_GROUP_PIXELS 25U
#define IPU3_GROUP_BYTES 32U

/* What the converter reads: sensor size and row stride of 16-bit samples, and the size of a complete captured buffer. */
struct raw_frame {
	unsigned int width, height, stride;
	size_t captured_bytes;
	unsigned int packed_stride;	/* IPU3 only */
	int flip;			/* IPU3 only: the sensor delivers the bottom row first */
};

static unsigned int ipu3_bytes_per_line(unsigned int width)
{
	return (width + 2 * IPU3_GROUP_PIXELS - 1) / (2 * IPU3_GROUP_PIXELS) * 2 * IPU3_GROUP_BYTES;
}

static void ipu3_unpack_row(const unsigned char *in, uint16_t *out, unsigned int width)
{
	unsigned int x = 0;

	for (; x + IPU3_GROUP_PIXELS <= width; x += IPU3_GROUP_PIXELS, in += IPU3_GROUP_BYTES) {
		for (unsigned int i = 0; i < 6; i++) {	/* 6 x 4 pixels in 5 bytes each */
			uint32_t low;
			memcpy(&low, in + 5 * i, sizeof(low));
			uint64_t v = low | (uint64_t)in[5 * i + 4] << 32;
			uint16_t *o = out + x + 4 * i;
			o[0] = v & 1023;
			o[1] = (v >> 10) & 1023;
			o[2] = (v >> 20) & 1023;
			o[3] = (v >> 30) & 1023;
		}
		out[x + 24] = (uint16_t)(in[30] | (in[31] & 3) << 8);
	}
	for (unsigned int i = 0; x < width; x++, i++) {
		const unsigned char *b = in + i * 10 / 8;
		out[x] = (uint16_t)(((b[0] | b[1] << 8) >> (i * 10 % 8)) & 1023);
	}
}

struct ipu3_unpack_job {
	const unsigned char *in;
	uint16_t *out;
	const struct raw_frame *frame;
};

static void ipu3_unpack_rows(void *ctx, unsigned int row0, unsigned int row1)
{
	const struct ipu3_unpack_job *job = ctx;

	for (unsigned int y = row0; y < row1; y++) {
		unsigned int from = job->frame->flip ? job->frame->height - 1 - y : y;
		ipu3_unpack_row(job->in + (size_t)from * job->frame->packed_stride,
				job->out + (size_t)y * (job->frame->stride / 2), job->frame->width);
	}
}

static void ipu3_unpack(const void *packed, const struct raw_frame *frame, uint16_t *out)
{
	struct ipu3_unpack_job job = { packed, out, frame };

	run_bands(ipu3_unpack_rows, &job, frame->height);
}

static __u32 ipu3_pixel_format(__u32 code)
{
	switch (code) {
	case MEDIA_BUS_FMT_SGRBG10_1X10: return V4L2_PIX_FMT_IPU3_SGRBG10;
	case MEDIA_BUS_FMT_SBGGR10_1X10: return V4L2_PIX_FMT_IPU3_SBGGR10;
	case MEDIA_BUS_FMT_SRGGB10_1X10: return V4L2_PIX_FMT_IPU3_SRGGB10;
	case MEDIA_BUS_FMT_SGBRG10_1X10: return V4L2_PIX_FMT_IPU3_SGBRG10;
	default: return 0;
	}
}

/* The colour order after turning a frame with an even number of rows upside down. */
static __u32 ipu3_flipped_code(__u32 code)
{
	switch (code) {
	case MEDIA_BUS_FMT_SGRBG10_1X10: return MEDIA_BUS_FMT_SBGGR10_1X10;
	case MEDIA_BUS_FMT_SBGGR10_1X10: return MEDIA_BUS_FMT_SGRBG10_1X10;
	case MEDIA_BUS_FMT_SRGGB10_1X10: return MEDIA_BUS_FMT_SGBRG10_1X10;
	case MEDIA_BUS_FMT_SGBRG10_1X10: return MEDIA_BUS_FMT_SRGGB10_1X10;
	default: return code;
	}
}

/*
 * As find_path() for the IPU6, with p->output the sensor's own link: that is the one to enable here.
 * It may be on already (an earlier run leaves it on, which is harmless: each sensor has its own receiver).
 */
static int ipu3_find_path(const struct graph *g, const struct media_v2_topology *t,
			  const char *sensor_name, struct path *p)
{
	size_t n = strlen(sensor_name);
	unsigned int count = 0;

	memset(p, 0, sizeof(*p));
	for (__u32 i = 0; i < t->num_entities; i++)
		if (!strncmp(g->entities[i].name, sensor_name, n) && g->entities[i].name[n] == ' ') {
			p->sensor = &g->entities[i];
			count++;
		}
	if (count != 1) {
		fprintf(stderr, "%s: expected one sensor, found %u\n", sensor_name, count);
		return -1;
	}
	for (__u32 i = 0; i < t->num_links; i++) {
		const struct media_v2_link *l = &g->links[i];
		const struct media_v2_pad *src = pad(g, t, l->source_id), *dst = pad(g, t, l->sink_id);
		const struct media_v2_entity *to = dst ? entity(g, t, dst->entity_id) : NULL;

		if ((l->flags & MEDIA_LNK_FL_LINK_TYPE) || !src || !to || src->entity_id != p->sensor->id ||
		    strncmp(to->name, "ipu3-csi2 ", 10))
			continue;
		p->sensor_pad = src;
		p->csi_sink = dst;
		p->csi = to;
		p->output = l;
	}
	if (!p->csi) {
		fprintf(stderr, "%s: not connected to an IPU3 receiver\n", sensor_name);
		return -1;
	}
	for (__u32 i = 0; i < t->num_links; i++) {
		const struct media_v2_link *l = &g->links[i];
		const struct media_v2_pad *src = pad(g, t, l->source_id), *dst = pad(g, t, l->sink_id);
		const struct media_v2_entity *to = dst ? entity(g, t, dst->entity_id) : NULL;

		if ((l->flags & MEDIA_LNK_FL_LINK_TYPE) || !src || !to || src->entity_id != p->csi->id ||
		    strncmp(to->name, "ipu3-cio2 ", 10) || !(l->flags & MEDIA_LNK_FL_ENABLED))
			continue;
		p->csi_source = src;
		p->video_pad = dst;
		p->video = to;
	}
	if (!p->video) {
		fprintf(stderr, "%s: no capture node behind %s\n", sensor_name, p->csi->name);
		return -1;
	}
	return 0;
}

static int ipu3_enable_sensor_link(int mfd, const struct path *p)
{
	struct media_link_desc d = {
		.source = { .entity = p->sensor->id, .index = (__u16)p->sensor_pad->index, .flags = p->sensor_pad->flags },
		.sink = { .entity = p->csi->id, .index = (__u16)p->csi_sink->index, .flags = p->csi_sink->flags },
		.flags = MEDIA_LNK_FL_ENABLED,
	};

	if (p->output->flags & MEDIA_LNK_FL_ENABLED)
		return 0;
	if (bridge_ioctl(mfd, MEDIA_IOC_SETUP_LINK, &d)) {
		perror("enable the sensor's media link");
		return -1;
	}
	return 0;
}

/*
 * Sensor mode, receiver and capture format. On success *sensor holds the sensor's format and *frame what
 * the converter gets. The frame length is set too: ov5693 picks 60 frames per second for its binned mode.
 */
static int ipu3_configure(int mfd, int sfd, int cfd, int vfd, const struct path *p,
			  const struct sensor_profile *profile, struct v4l2_subdev_format *sensor,
			  struct raw_frame *frame)
{
	struct v4l2_format video = { .type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE };
	struct v4l2_pix_format_mplane *pix = &video.fmt.pix_mp;
	struct v4l2_subdev_format receiver;
	__u32 fourcc;

	if (ipu3_enable_sensor_link(mfd, p))
		return -1;
	sensor->which = V4L2_SUBDEV_FORMAT_ACTIVE;
	sensor->pad = p->sensor_pad->index;
	if (bridge_ioctl(sfd, VIDIOC_SUBDEV_G_FMT, sensor)) {
		perror("read the sensor format");
		return -1;
	}
	if (profile->width) {
		sensor->format.width = profile->width;
		sensor->format.height = profile->height;
		if (bridge_ioctl(sfd, VIDIOC_SUBDEV_S_FMT, sensor)) {
			perror("set the sensor format");
			return -1;
		}
		if (sensor->format.width != profile->width || sensor->format.height != profile->height)
			printf("ipu3: %s gives %ux%u instead of %ux%u\n", profile->entity, sensor->format.width,
			       sensor->format.height, profile->width, profile->height);
	}
	if (profile->frame_lines > sensor->format.height) {
		struct v4l2_control c = {
			.id = V4L2_CID_VBLANK, .value = (int)(profile->frame_lines - sensor->format.height)
		};
		if (bridge_ioctl(sfd, VIDIOC_S_CTRL, &c))
			perror("ipu3: set the frame length");
	}
	fourcc = ipu3_pixel_format(sensor->format.code);
	if (!fourcc) {
		fprintf(stderr, "ipu3: unsupported sensor bus code 0x%x\n", sensor->format.code);
		return -1;
	}
	receiver = *sensor;
	receiver.pad = p->csi_sink->index;
	receiver.format.field = V4L2_FIELD_NONE;
	if (bridge_ioctl(cfd, VIDIOC_SUBDEV_S_FMT, &receiver) || receiver.format.code != sensor->format.code ||
	    receiver.format.width != sensor->format.width || receiver.format.height != sensor->format.height) {
		fprintf(stderr, "ipu3: receiver does not take 0x%x %ux%u\n", sensor->format.code,
			sensor->format.width, sensor->format.height);
		return -1;
	}
	pix->width = sensor->format.width;
	pix->height = sensor->format.height;
	pix->pixelformat = fourcc;
	pix->field = V4L2_FIELD_NONE;
	pix->num_planes = 1;
	if (bridge_ioctl(vfd, VIDIOC_S_FMT, &video) || pix->pixelformat != fourcc || pix->num_planes != 1 ||
	    pix->width != sensor->format.width || pix->height != sensor->format.height ||
	    pix->plane_fmt[0].bytesperline < ipu3_bytes_per_line(pix->width) ||
	    (uint64_t)pix->plane_fmt[0].sizeimage < (uint64_t)pix->plane_fmt[0].bytesperline * pix->height ||
	    pix->plane_fmt[0].sizeimage > MAX_FRAME_BYTES) {
		fprintf(stderr, "ipu3: capture format rejected or adjusted\n");
		return -1;
	}
	frame->width = pix->width;
	frame->height = pix->height;
	frame->stride = pix->width * 2;
	frame->packed_stride = pix->plane_fmt[0].bytesperline;
	frame->captured_bytes = (size_t)pix->plane_fmt[0].bytesperline * pix->height;
	printf("raw format=0x%x %ux%u packed stride=%u image=%u\n", fourcc, pix->width, pix->height,
	       frame->packed_stride, pix->plane_fmt[0].sizeimage);
	return 0;
}
