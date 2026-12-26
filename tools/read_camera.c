// SPDX-License-Identifier: GPL-2.0
/*
 * Test program, never shipped: an app's view of a camera bridge. Reads YUYV frames from a loopback device and prints,
 * once a second, the frame rate and the mean Y, U, V of six parts of the picture: left, middle and right third of the
 * top (10 to 15 % of the height) and of the body (40 to 90 %).
 *
 *   read_camera /dev/videoN SECONDS
 */
#include <errno.h>
#include <fcntl.h>
#include <linux/videodev2.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

static double now(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec + t.tv_nsec / 1e9;
}

static void part(const unsigned char *p, unsigned w, unsigned h, unsigned stride, int third, double top, double bottom)
{
	unsigned x0 = (w * third / 3 + w / 24) & ~1U, x1 = (w * (third + 1) / 3 - w / 24) & ~1U;
	double y = 0, u = 0, v = 0;
	unsigned long n = 0;

	for (unsigned line = h * top; line < h * bottom; line++)
		for (unsigned x = x0; x < x1; x += 2, n++) {
			const unsigned char *at = p + (size_t)line * stride + x * 2;

			y += (at[0] + at[2]) / 2.0;
			u += at[1];
			v += at[3];
		}
	printf(" %.0f/%.0f/%.0f", y / n, u / n, v / n);
}

int main(int argc, char **argv)
{
	struct v4l2_format f = { .type = V4L2_BUF_TYPE_VIDEO_CAPTURE };
	/* All 8 of v4l2loopback's buffers: it hands out the writer's, also those beyond the number asked for. */
	struct v4l2_requestbuffers r = { .count = 8, .type = V4L2_BUF_TYPE_VIDEO_CAPTURE, .memory = V4L2_MEMORY_MMAP };
	int type = V4L2_BUF_TYPE_VIDEO_CAPTURE, fd, frames = 0, total = 0;
	unsigned char *map[8] = { NULL };
	double end, mark;

	if (argc != 3 || (fd = open(argv[1], O_RDWR | O_NONBLOCK)) < 0) {
		fprintf(stderr, "read_camera /dev/videoN SECONDS: %s\n", strerror(errno));
		return 2;
	}
	f.fmt.pix.width = 1280;
	f.fmt.pix.height = 720;
	f.fmt.pix.pixelformat = V4L2_PIX_FMT_YUYV;
	if (ioctl(fd, VIDIOC_S_FMT, &f) || ioctl(fd, VIDIOC_REQBUFS, &r) || r.count > 8) {
		perror("format or buffers");
		return 1;
	}
	for (unsigned i = 0; i < r.count; i++) {
		struct v4l2_buffer b = { .index = i, .type = type, .memory = V4L2_MEMORY_MMAP };

		if (ioctl(fd, VIDIOC_QUERYBUF, &b) ||
		    (map[i] = mmap(NULL, b.length, PROT_READ, MAP_SHARED, fd, b.m.offset)) == MAP_FAILED ||
		    ioctl(fd, VIDIOC_QBUF, &b)) {
			perror("buffer");
			return 1;
		}
	}
	if (ioctl(fd, VIDIOC_STREAMON, &type)) {
		perror("stream on");
		return 1;
	}
	printf("READ %s %ux%u stride %u\n", argv[1], f.fmt.pix.width, f.fmt.pix.height, f.fmt.pix.bytesperline);
	mark = now();
	end = mark + atof(argv[2]);
	while (now() < end) {
		struct v4l2_buffer b = { .type = type, .memory = V4L2_MEMORY_MMAP };
		struct pollfd p = { .fd = fd, .events = POLLIN };

		if (poll(&p, 1, 500) <= 0 || ioctl(fd, VIDIOC_DQBUF, &b)) {
			usleep(5000);
			continue;
		}
		if (b.index >= 8 || !map[b.index]) {
			fprintf(stderr, "buffer %u of %u\n", b.index, r.count);
			return 1;
		}
		frames++;
		total++;
		if (now() - mark >= 1) {
			printf("READ %s %.1f fps top", argv[1], frames / (now() - mark));
			for (int i = 0; i < 3; i++)
				part(map[b.index], f.fmt.pix.width, f.fmt.pix.height, f.fmt.pix.bytesperline, i, 0.10, 0.15);
			printf(" body");
			for (int i = 0; i < 3; i++)
				part(map[b.index], f.fmt.pix.width, f.fmt.pix.height, f.fmt.pix.bytesperline, i, 0.40, 0.90);
			printf("\n");
			fflush(stdout);
			frames = 0;
			mark = now();
		}
		ioctl(fd, VIDIOC_QBUF, &b);
	}
	ioctl(fd, VIDIOC_STREAMOFF, &type);
	printf("READ %s done, %d frames\n", argv[1], total);
	return total ? 0 : 1;
}
