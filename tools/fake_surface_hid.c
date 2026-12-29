// A pretend Surface Pro 5 for tests: Type Cover (045e:09c0), lid and motion sensor hub, for the real kernel drivers.
// Used by tools/test_surface_tablet_qemu.py. Not shipped.
//
//   fake_surface_hid run FIFO     create devices as told by the words that arrive in FIFO:
//     hub                         the sensor hub appears (accelerometer, gyroscope, light sensor)
//     accel X Y Z                 what the accelerometer measures, in mg, HID sign (lying on its back: 0 0 -1000)
//     cover flat|folded|closed    the cover's position; attaches it when it is not there
//     cover ... unnoticed         the same, but it does not tell the machine; it only answers when asked
//     cover ... when asked        it moves while the machine asks: it tells the new position, then the answer with the old one comes
//     cover off                   the cover is taken off
//     lid open|closed
//   fake_surface_hid switches     print every lid and tablet mode switch: "SW NAME lid|tablet 0|1"
//
// The cover's descriptor has what the driver looks for (kernel/surface_patch/0003-surface-typecover.patch): a keyboard and the
// vendor collection with the position (0x22 = keys up, 0x33 = folded back, 0x13 = closed). Do not suspend with it: on suspend the
// driver talks to the cover's USB device, which a uhid device does not have.
#define _GNU_SOURCE   // O_PATH
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uhid.h>
#include <linux/uinput.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static const unsigned char cover_rd[] = {
  0x05, 0x01, 0x09, 0x06, 0xa1, 0x01, 0x85, 0x01,               // keyboard, report 1
  0x05, 0x07, 0x19, 0xe0, 0x29, 0xe7, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x08, 0x81, 0x02,
  0x19, 0x00, 0x29, 0x91, 0x26, 0xff, 0x00, 0x75, 0x08, 0x95, 0x06, 0x81, 0x00, 0xc0,
  0x06, 0x05, 0xff, 0x09, 0x50, 0xa1, 0x01, 0x85, 0x20,         // ff050050, report 0x20
  0x09, 0x72, 0x15, 0x00, 0x26, 0xff, 0x00, 0x75, 0x08, 0x95, 0x01, 0x81, 0x02, 0xc0,
};

#define FEATURES(id)                                                                                                         \
  0x85, id, 0x05, 0x20,                                                                                                      \
  0x0a, 0x16, 0x03, 0x15, 0x01, 0x25, 0x06, 0x75, 0x08, 0x95, 0x01, 0xa1, 0x02,        /* reporting state */                 \
  0x0a, 0x40, 0x08, 0x0a, 0x41, 0x08, 0x0a, 0x42, 0x08, 0x0a, 0x43, 0x08, 0x0a, 0x44, 0x08, 0x0a, 0x45, 0x08, 0xb1, 0x00, 0xc0, \
  0x0a, 0x19, 0x03, 0x15, 0x01, 0x25, 0x06, 0x75, 0x08, 0x95, 0x01, 0xa1, 0x02,        /* power state */                     \
  0x0a, 0x50, 0x08, 0x0a, 0x51, 0x08, 0x0a, 0x52, 0x08, 0x0a, 0x53, 0x08, 0x0a, 0x54, 0x08, 0x0a, 0x55, 0x08, 0xb1, 0x00, 0xc0, \
  0x0a, 0x0e, 0x03, 0x15, 0x00, 0x27, 0xff, 0xff, 0xff, 0x7f, 0x75, 0x20, 0x95, 0x01, 0x55, 0x00, 0xb1, 0x02   /* interval, ms */
#define AXIS(usage) 0x0a, usage, 0x04, 0x81, 0x02
#define SENSOR3(id, sensor, a, b, c, unit, expo)                                                                             \
  0x05, 0x20, 0x09, sensor, 0xa1, 0x00, FEATURES(id),                                                                        \
  0x16, 0x01, 0x80, 0x26, 0xff, 0x7f, 0x75, 0x10, 0x95, 0x01, 0x65, unit, 0x55, expo, AXIS(a), AXIS(b), AXIS(c),             \
  0x65, 0x00, 0x55, 0x00, 0xc0
static const unsigned char hub_rd[] = {
  0x05, 0x20, 0x09, 0x01, 0xa1, 0x01,
  SENSOR3(1, 0x73, 0x53, 0x54, 0x55, 0x1a, 0x0d),               // accelerometer, 0.001 g
  SENSOR3(2, 0x76, 0x57, 0x58, 0x59, 0x15, 0x0e),               // gyroscope, 0.01 degree/s
  0x05, 0x20, 0x09, 0x41, 0xa1, 0x00, FEATURES(3),              // light, 1 lux
  0x15, 0x00, 0x27, 0xff, 0xff, 0xff, 0x7f, 0x75, 0x20, 0x95, 0x01, 0x55, 0x00, 0x0a, 0xd1, 0x04, 0x81, 0x02, 0xc0,
  0xc0,
};

struct sensor { unsigned char reporting, power; unsigned interval; long long next; };
static struct sensor sensors[4];   // by report id
static int accel[3] = {0, 0, -1000}, position = 0x22, next_position = -1;
static int dev = AT_FDCWD;   // /dev, held open: a program started before the change to Android's root no longer finds it by name

static void send_uhid(int fd, struct uhid_event *e) {
  if (write(fd, e, sizeof *e) != sizeof *e) { fprintf(stderr, "uhid: %s\n", strerror(errno)); exit(1); }
}
static void input(int fd, const void *data, unsigned n) {
  struct uhid_event e = {.type = UHID_INPUT2};
  e.u.input2.size = n;
  memcpy(e.u.input2.data, data, n);
  send_uhid(fd, &e);
}
static int create(const char *name, unsigned bus, unsigned vendor, unsigned product, const unsigned char *rd, unsigned n) {
  int fd = openat(dev, "uhid", O_RDWR | O_CLOEXEC | O_NONBLOCK);
  if (fd < 0) { perror("/dev/uhid"); exit(1); }
  struct uhid_event e = {.type = UHID_CREATE2};
  snprintf((char *)e.u.create2.name, sizeof e.u.create2.name, "%s", name);
  e.u.create2.bus = bus; e.u.create2.vendor = vendor; e.u.create2.product = product; e.u.create2.rd_size = n;
  memcpy(e.u.create2.rd_data, rd, n);
  send_uhid(fd, &e);
  return fd;
}
static unsigned feature(int id, unsigned char *b) {
  struct sensor *s = &sensors[id];
  b[0] = id; b[1] = s->reporting; b[2] = s->power;
  memcpy(b + 3, &s->interval, 4);
  return 7;
}

// Answer the kernel's questions.
static void serve(int fd) {
  struct uhid_event e, r;
  while (read(fd, &e, sizeof e) > 0) {
    memset(&r, 0, sizeof r);
    if (e.type == UHID_GET_REPORT) {
      r.type = UHID_GET_REPORT_REPLY;
      r.u.get_report_reply.id = e.u.get_report.id;
      if (e.u.get_report.rnum == 0x20) {
        int now = position;
        if (next_position >= 0) { position = next_position; next_position = -1; input(fd, (unsigned char[]){0x20, position}, 2); }
        r.u.get_report_reply.data[0] = 0x20; r.u.get_report_reply.data[1] = now;
        r.u.get_report_reply.size = 2;
      } else if (e.u.get_report.rnum >= 1 && e.u.get_report.rnum <= 3 && e.u.get_report.rtype == UHID_FEATURE_REPORT) {
        r.u.get_report_reply.size = feature(e.u.get_report.rnum, r.u.get_report_reply.data);
      } else {
        r.u.get_report_reply.err = EIO;
      }
      send_uhid(fd, &r);
    } else if (e.type == UHID_SET_REPORT) {
      const unsigned char *d = e.u.set_report.data;
      r.type = UHID_SET_REPORT_REPLY;
      r.u.set_report_reply.id = e.u.set_report.id;
      if (e.u.set_report.rtype == UHID_FEATURE_REPORT && e.u.set_report.size >= 7 && d[0] >= 1 && d[0] <= 3) {
        struct sensor *s = &sensors[d[0]];
        s->reporting = d[1]; s->power = d[2]; memcpy(&s->interval, d + 3, 4);
        printf("sensor %d: reporting %d power %d interval %u\n", d[0], d[1], d[2], s->interval);
      }
      send_uhid(fd, &r);
    }
  }
}

static long long now_ms(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

// A sensor reports while it has full power and is told to report all events (the values the driver sets: usage index + 1).
static void measure(int fd) {
  for (int id = 1; id <= 3; id++) {
    struct sensor *s = &sensors[id];
    if (s->reporting != 2 || s->power != 2 || now_ms() < s->next) continue;
    s->next = now_ms() + (s->interval ? s->interval : 100);
    unsigned char b[8] = {id};
    if (id == 3) { unsigned lux = 300; memcpy(b + 1, &lux, 4); input(fd, b, 5); continue; }
    for (int i = 0; i < 3; i++) { short v = id == 1 ? accel[i] : 0; memcpy(b + 1 + 2 * i, &v, 2); }
    input(fd, b, 7);
  }
}

static int make_lid(void) {
  int fd = openat(dev, "uinput", O_WRONLY | O_CLOEXEC);
  struct uinput_setup s;
  memset(&s, 0, sizeof s);
  s.id.bustype = BUS_HOST; s.id.product = 5;
  snprintf(s.name, sizeof s.name, "Lid Switch");
  if (fd < 0 || ioctl(fd, UI_SET_EVBIT, EV_SW) < 0 || ioctl(fd, UI_SET_SWBIT, SW_LID) < 0 || ioctl(fd, UI_DEV_SETUP, &s) < 0 ||
      ioctl(fd, UI_DEV_CREATE) < 0) { perror("lid"); exit(1); }
  return fd;
}

static void run(const char *fifo) {
  int in = open(fifo, O_RDWR | O_CLOEXEC | O_NONBLOCK), hub = -1, cover = -1, lid = -1;
  if (in < 0) { perror(fifo); exit(1); }
  dev = open("/dev", O_PATH | O_DIRECTORY | O_CLOEXEC);
  setvbuf(stdout, NULL, _IOLBF, 0);
  for (;;) {
    struct pollfd p[] = {{.fd = in, .events = POLLIN}, {.fd = hub, .events = POLLIN}, {.fd = cover, .events = POLLIN}};
    poll(p, 3, hub >= 0 ? 5 : -1);
    if (hub >= 0) { serve(hub); measure(hub); }
    if (cover >= 0) serve(cover);
    char buf[512];
    ssize_t n = read(in, buf, sizeof buf - 1);
    if (n <= 0) continue;
    buf[n] = 0;
    for (char *save, *line = strtok_r(buf, "\n", &save); line; line = strtok_r(NULL, "\n", &save)) {
      int v[3];
      printf("> %s\n", line);
      if (!strcmp(line, "hub") && hub < 0) {
        hub = create("hid-ishtp 8087:0AC2", BUS_INTEL_ISHTP, 0x8087, 0x0ac2, hub_rd, sizeof hub_rd);
      } else if (sscanf(line, "accel %d %d %d", v, v + 1, v + 2) == 3) {
        memcpy(accel, v, sizeof accel);
      } else if (!strncmp(line, "lid ", 4)) {
        if (lid < 0) lid = make_lid();
        struct input_event ev[2] = {{.type = EV_SW, .code = SW_LID, .value = !strcmp(line + 4, "closed")}, {.type = EV_SYN}};
        if (write(lid, ev, sizeof ev) < 0) perror("lid");
      } else if (!strcmp(line, "cover off")) {
        if (cover >= 0) close(cover);
        cover = -1;
      } else if (!strncmp(line, "cover ", 6)) {
        int p = !strncmp(line + 6, "flat", 4) ? 0x22 : !strncmp(line + 6, "folded", 6) ? 0x33 : 0x13;
        if (strstr(line, "when asked")) { next_position = p; continue; }
        position = p;
        if (cover < 0) cover = create("Microsoft Surface Type Cover", BUS_USB, 0x045e, 0x09c0, cover_rd, sizeof cover_rd);
        else if (!strstr(line, "unnoticed")) input(cover, (unsigned char[]){0x20, position}, 2);
      } else {
        printf("unknown command\n");
      }
    }
  }
}

static void switches(void) {
  DIR *d = opendir("/dev/input");
  for (struct dirent *e; d && (e = readdir(d));) {
    char path[300], name[80] = "";
    unsigned long have = 0, on = 0;
    snprintf(path, sizeof path, "/dev/input/%s", e->d_name);
    int fd = strncmp(e->d_name, "event", 5) ? -1 : open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) continue;
    ioctl(fd, EVIOCGNAME(sizeof name - 1), name);
    ioctl(fd, EVIOCGBIT(EV_SW, sizeof have), &have);
    ioctl(fd, EVIOCGSW(sizeof on), &on);
    if (have & 1 << SW_LID) printf("SW %s lid %lu\n", name, on >> SW_LID & 1);
    if (have & 1 << SW_TABLET_MODE) printf("SW %s tablet %lu\n", name, on >> SW_TABLET_MODE & 1);
    close(fd);
  }
}

int main(int argc, char **argv) {
  if (argc == 3 && !strcmp(argv[1], "run")) run(argv[2]);
  if (argc == 2 && !strcmp(argv[1], "switches")) { switches(); return 0; }
  fprintf(stderr, "usage: fake_surface_hid run FIFO | switches\n");
  return 2;
}
