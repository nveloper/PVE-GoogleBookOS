/*
 * Host tests of the camera bridge's IPU3 side (kernel/ipu3-input.c) and of the Surface Pro 5 sensor
 * profiles in kernel/ipu6-loopback.c. Built and run by tools/test_ipu3_input.sh. The part that needs a
 * kernel (media graph, multi-planar queue, idle stop) is tested with tools/fake_ipu3.c.
 */
#define CAMERA_BRIDGE_TEST
#include "../kernel/ipu6-loopback.c"

static int failures;

static void check(int ok, const char *what)
{
	if (!ok) {
		printf("FAIL: %s\n", what);
		failures++;
	}
}

/* The format's definition, one bit at a time: pixel i of a group occupies bits 10*i to 10*i+9. */
static void pack_reference(const uint16_t *in, unsigned int width, unsigned char *out, unsigned int bytes)
{
	memset(out, 0, bytes);
	for (unsigned int x = 0; x < width; x++) {
		unsigned char *group = out + x / 25 * 32;
		for (unsigned int bit = 0; bit < 10; bit++) {
			unsigned int at = x % 25 * 10 + bit;
			if (in[x] >> bit & 1)
				group[at / 8] |= (unsigned char)(1u << (at % 8));
		}
	}
}

static void test_unpack(void)
{
	const unsigned int widths[] = { 1632, 1296, 3264, 2592, 50, 24, 26, 10 };

	check(ipu3_bytes_per_line(50) == 64 && ipu3_bytes_per_line(51) == 128 && ipu3_bytes_per_line(1632) == 2112 &&
	      ipu3_bytes_per_line(1296) == 1664, "bytes per line");
	for (unsigned int i = 0; i < sizeof(widths) / sizeof(widths[0]); i++) {
		struct raw_frame f = {
			.width = widths[i], .height = 7, .stride = widths[i] * 2,
			.packed_stride = ipu3_bytes_per_line(widths[i])
		};
		size_t pixels = (size_t)f.width * f.height;
		uint16_t *want = malloc(pixels * 2), *got = malloc(pixels * 2);
		/* Exact sizes, so that the address sanitizer build notices a read or write past the end. */
		unsigned char *packed = malloc((size_t)f.packed_stride * f.height);

		for (size_t n = 0; n < pixels; n++)
			want[n] = (uint16_t)(rand() & 1023);
		for (unsigned int y = 0; y < f.height; y++) {
			pack_reference(want + (size_t)y * f.width, f.width, packed + (size_t)y * f.packed_stride,
				       f.packed_stride);
			for (unsigned int g = 31; g < f.packed_stride; g += 32)	/* unused bits must not matter */
				packed[(size_t)y * f.packed_stride + g] |= 0xfc;
		}
		memset(got, 0xff, pixels * 2);
		ipu3_unpack(packed, &f, got);
		check(!memcmp(want, got, pixels * 2), "unpacked samples");
		f.flip = 1;
		ipu3_unpack(packed, &f, got);
		for (unsigned int y = 0; y < f.height; y++)
			check(!memcmp(want + (size_t)y * f.width, got + (size_t)(f.height - 1 - y) * f.width, f.stride),
			      "flipped: bottom row first");
		free(want);
		free(got);
		free(packed);
	}
}

static void test_profiles(void)
{
	const struct sensor_profile *front = find_sensor_profile("ov5693"), *rear = find_sensor_profile("ov8865");

	check(front && rear && !front->rgbir && !rear->rgbir, "profiles exist, plain Bayer");
	if (!front || !rear)
		return;
	check(front->width * 9 >= OUT_HEIGHT * 16 && rear->width >= OUT_WIDTH, "sensor modes cover the output");
	check(!select_cfa(rear, MEDIA_BUS_FMT_SBGGR10_1X10) && channel_at(0, 0) == 2 && channel_at(1, 1) == 0,
	      "BGGR order");
	/* B G / G R with the rows exchanged is G R / B G */
	check(!select_cfa(rear, ipu3_flipped_code(MEDIA_BUS_FMT_SBGGR10_1X10)) && channel_at(0, 1) == 0 &&
	      channel_at(1, 0) == 2, "GRBG order after a flip");
	const __u32 codes[] = { MEDIA_BUS_FMT_SGRBG10_1X10, MEDIA_BUS_FMT_SBGGR10_1X10, MEDIA_BUS_FMT_SRGGB10_1X10,
				MEDIA_BUS_FMT_SGBRG10_1X10 };
	for (int i = 0; i < 4; i++)
		check(ipu3_flipped_code(codes[i]) != codes[i] && ipu3_flipped_code(ipu3_flipped_code(codes[i])) == codes[i],
		      "flipping twice gives the same order");
	check(!find_sensor_profile("ov5675")->width && !find_sensor_profile("ov8856")->af,
	      "Latitude profiles keep the driver's values");
}

/* What ov5693.c and ov8865.c report after ipu3_configure(), through the same code as on the tablet. */
static struct ae_state sp5_ae(int rear)
{
	struct ae_state ae = { .fd = -1, .enabled = 1 };
	struct v4l2_queryctrl e = { .id = V4L2_CID_EXPOSURE, .minimum = 1, .maximum = 2071, .step = 1, .default_value = 2071 };
	struct v4l2_queryctrl a = { .id = V4L2_CID_ANALOGUE_GAIN, .minimum = 1, .maximum = 127, .step = 1, .default_value = 8 };
	struct v4l2_queryctrl d = { .id = V4L2_CID_DIGITAL_GAIN, .minimum = 1, .maximum = 4095, .step = 1, .default_value = 1024 };
	struct v4l2_queryctrl v = { .id = V4L2_CID_VBLANK, .minimum = 4, .maximum = 65535 - 972, .step = 1, .default_value = 66 };
	int height = 972, vblank = 1107;

	if (rear) {
		height = 1224;
		vblank = 24;
		e.minimum = 2;
		e.maximum = 1240;
		a = (struct v4l2_queryctrl){ .id = V4L2_CID_ANALOGUE_GAIN, .minimum = 128, .maximum = 2048, .step = 128,
					     .default_value = 128 };
		v.default_value = 24;
		v.maximum = 65535 - 1224;
	}
	check(!ae_control_from_query(&ae.exposure, &e, rear ? 32 : 1038 - 8), "exposure control");
	check(!ae_control_from_query(&ae.again, &a, rear ? 128 : 8), "gain control");
	if (!rear)
		check(!ae_control_from_query(&ae.dgain, &d, 1024), "digital gain control");
	check(!ae_control_from_query(&ae.vblank, &v, vblank), "vblank control");
	ae_use_profile(&ae, find_sensor_profile(rear ? "ov8865" : "ov5693"), height);
	ae_frame_limits(&ae, height);
	return ae;
}

/* Brightness the sensor would deliver, relative to one line at 1x. */
static double light(const struct ae_state *ae, int rear)
{
	double gain = rear ? ae->again.value / 128.0 : ae->again.value / 16.0 * ae->dgain.value / 1024.0;

	return ae->exposure.value * gain;
}

static void test_exposure(int rear)
{
	const char *who = rear ? "rear" : "front";
	struct ae_state ae = sp5_ae(rear);
	int frame = rear ? 1248 : 2079, height = rear ? 1224 : 972;

	check(ae.again.min == (rear ? 128 : 16), "1x gain code");
	check(rear || ae.dgain.min == 1024, "1x digital gain code");
	check(ae.margin == 8 && ae.base_max == frame - 8 && ae.long_max == 2 * frame - 8, "frame limits (30 and 15 fps)");
	check(fabs(ae_frame_ms(&ae) - 1000.0 / 30) < 0.01, "33 ms frame");

	/* From dark to bright and back over five decades: it settles at the target every time. */
	for (int i = 0; i < 40; i++) {
		double scene = pow(10.0, 1.0 - (i < 20 ? i : 39 - i) * 0.25);	/* raw units per line at 1x */
		double mean = 0;
		int changes = 0;
		for (int n = 0; n < 60; n++) {
			mean = scene * light(&ae, rear);
			int moved = ae_update(&ae, mean > RAW_RANGE ? RAW_RANGE : mean);
			if (n >= 40)
				changes += moved;
			check(!rear || (ae.again.value % 128 == 0 && ae.again.value <= 1984), "whole gain steps");
			check(ae.exposure.value + 8 <= height + ae.vblank.value, "exposure fits the frame");
		}
		int at_limit = light(&ae, rear) >= 0.99 * (rear ? 2488 * 15.0 : 4150 * 127 / 16.0 * 4095 / 1024) ||
			       ae.exposure.value <= 2;
		if (changes || (!at_limit && fabs(mean / AE_TARGET - 1) > AE_DEADBAND + 0.02)) {
			printf("FAIL: %s exposure at scene %.4f: mean %.1f (target %.1f), %d late changes, exposure %d gain %d\n",
			       who, scene, mean, AE_TARGET, changes, ae.exposure.value, ae.again.value);
			failures++;
		}
	}
	/* The first change from the rest state leaves the picture's brightness where AE meant it to be. */
	ae = sp5_ae(rear);
	ae_plan(&ae, ae.base_max * 1.3);
	check(fabs(light(&ae, rear) / (ae.base_max * 1.3) - 1) < 0.01, "a gain of 1.3x comes out as 1.3x");
}

static void focus_frame(uint16_t *f, unsigned int w, unsigned int h, int lens, int target)
{
	double contrast = 1.0 / (1.0 + abs(lens - target) / 40.0);

	for (unsigned int y = 0; y < h; y++)
		for (unsigned int x = 0; x < w; x++)
			f[y * w + x] = (uint16_t)(BLACK_LEVEL + 300 + (((x / 3) & 1) ? 1 : -1) * 200 * contrast);
}

/* The whole DW9719 range, both ends included, without running past the lens limits. */
static void test_focus(void)
{
	static uint16_t f[192 * 144];
	const int targets[] = { 0, 5, 200, 511, 700, 960, 1010, 1023 };

	af_range = find_sensor_profile("ov8865")->af;
	for (unsigned int t = 0; t < sizeof(targets) / sizeof(targets[0]); t++) {
		struct af_state af = { .fd = -1, .present = 1, .min = 0, .max = 1023 };
		int frames = 0, busy = 1;

		af_start(&af);
		while (busy && frames < 400) {
			focus_frame(f, 192, 144, af.value, targets[t]);
			busy = af_frame(&af, f, 192, 144, 192 * 2);
			frames++;
		}
		if (busy || abs(af.value - targets[t]) > 16 || frames > 90) {
			printf("FAIL: focus target %d: at %d after %d frames\n", targets[t], af.value, frames);
			failures++;
		}
	}
	check(strlen(af_curve) < sizeof(af_curve) - 1, "scan log fits");
	af_range = &af_range_dw9714;
}

/* The capture queue calls: one plane, and its length and offset instead of the buffer's. */
static int queue_calls, queue_bad;
static int fake_queue(int fd, unsigned long request, void *arg)
{
	struct v4l2_buffer *b = arg;

	(void)fd;
	queue_calls++;
	if (request == VIDIOC_REQBUFS)
		queue_bad |= ((struct v4l2_requestbuffers *)arg)->type != V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
	else if (request == VIDIOC_STREAMON || request == VIDIOC_STREAMOFF)
		queue_bad |= *(enum v4l2_buf_type *)arg != V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
	else
		queue_bad |= b->type != V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE || b->length != 1 || !b->m.planes;
	if (request == VIDIOC_QUERYBUF && !queue_bad)
		b->m.planes[0].length = 8192;
	return 0;
}

static void test_queue(void)
{
	FILE *f = tmpfile();
	struct capture c = { .fd = fileno(f), .mplane = 1, .min_size = 8000 };

	check(!ftruncate(c.fd, 65536), "backing file");
	bridge_ioctl_hook = fake_queue;
	check(!capture_start(&c) && c.streaming && c.count == 3 && c.buffers[2].length == 8192, "queue starts");
	check(!capture_pause(&c) && !c.streaming && c.count == 3, "pause keeps the buffers");
	check(!capture_resume(&c) && c.streaming, "resume");
	capture_stop(&c);
	check(!c.streaming && !c.count && !queue_bad && queue_calls == 15, "every call multi-planar");
	c.min_size = 9000;
	check(capture_start(&c) && !c.count, "a buffer that is too small is refused");
	bridge_ioctl_hook = NULL;
	fclose(f);
}

static void test_arguments(void)
{
	struct bridge_options o;
	static const struct { char *name; int flip, rotate180; } turns[] = {
		{ "0", 0, 0 }, { "180", 0, 1 }, { "flip", 1, 0 }, { "mirror", 1, 1 },
	};

	for (int i = 0; i < 4; i++) {
		char *args[] = { "x", "--sensor", "ov8865", "--rotate", turns[i].name, "/dev/media1", "/dev/video65" };

		check(!parse_bridge_args(7, args, &o) && o.flip == turns[i].flip && o.rotate180 == turns[i].rotate180 &&
		      !strcmp(o.profile->entity, "ov8865"), "--rotate");
	}
	char *wrong[] = { "x", "--rotate", "auto", "/dev/media1", "/dev/video65" };
	check(parse_bridge_args(5, wrong, &o), "unknown --rotate is refused");
}

int main(void)
{
	(void)capture_to_loopback;
	(void)probe; (void)load_calibration; (void)idle_stop_from_env; (void)ae_set_log_reset; (void)constrain_white_point;
	test_unpack();
	test_profiles();
	test_exposure(0);
	test_exposure(1);
	test_focus();
	test_queue();
	test_arguments();
	if (failures)
		return 1;
	puts("IPU3_INPUT_TEST_PASS");
	return 0;
}
