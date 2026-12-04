// gbos_vminput: input bridge for gbOS86 in a virtual machine (Proxmox VE noVNC / SPICE console).
//
// QEMU's absolute pointer (USB tablet, `tablet: 1`; virtio tablet) has ABS_X/ABS_Y and mouse buttons but no BTN_TOUCH, which
// Android does not take as a pointer (docs/proxmox-ve.md). This grabs it and re-emits it as a single-touch touchscreen with the
// same coordinate range: a click lands exactly where the console cursor is. Left button = touch, right button = Back,
// middle button = Home. Wheel = a short vertical swipe at the cursor.
// QEMU's keyboards (the i8042 "AT Translated Set 2 keyboard" and the QEMU USB/virtio keyboards) are grabbed and re-emitted
// through one uinput keyboard that Android sees as an ordinary external keyboard.
// Devices are rescanned every 2 s, so switching the tablet on in the PVE web UI works without a reboot. Logs to stdout.
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <poll.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define MAXDEV 16
#define BITS(n) (((n) + 8 * sizeof(long) - 1) / (8 * sizeof(long)))
#define TEST(b, a) (((a)[(b) / (8 * sizeof(long))] >> ((b) % (8 * sizeof(long)))) & 1)

enum { T_NONE, T_TABLET, T_KBD };
struct src { int fd; int type; char path[64]; };
static struct src srcs[MAXDEV];
static int nsrc;
static int touch_fd = -1, kbd_fd = -1;
static int cx, cy, touching, xmin, xmax = 32767, ymin, ymax = 32767;

static void logf_(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void logf_(const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  vprintf(fmt, ap);
  va_end(ap);
  putchar('\n');
  fflush(stdout);
}

static void emit(int fd, int type, int code, int val) {
  struct input_event ev;
  memset(&ev, 0, sizeof ev);
  ev.type = type; ev.code = code; ev.value = val;
  if (fd >= 0 && write(fd, &ev, sizeof ev) < 0) logf_("write: %s", strerror(errno));
}
static void syn(int fd) { emit(fd, EV_SYN, SYN_REPORT, 0); }

static int uinput_open(void) {
  int fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK | O_CLOEXEC);
  if (fd < 0) logf_("/dev/uinput: %s", strerror(errno));
  return fd;
}

static int make_touch(void) {
  int fd = uinput_open();
  if (fd < 0) return -1;
  ioctl(fd, UI_SET_EVBIT, EV_KEY); ioctl(fd, UI_SET_EVBIT, EV_ABS); ioctl(fd, UI_SET_EVBIT, EV_SYN);
  ioctl(fd, UI_SET_KEYBIT, BTN_TOUCH); ioctl(fd, UI_SET_KEYBIT, BTN_TOOL_FINGER);
  ioctl(fd, UI_SET_PROPBIT, INPUT_PROP_DIRECT);
  struct uinput_abs_setup a;
  memset(&a, 0, sizeof a);
  a.code = ABS_X; a.absinfo.minimum = xmin; a.absinfo.maximum = xmax; ioctl(fd, UI_ABS_SETUP, &a);
  a.code = ABS_Y; a.absinfo.minimum = ymin; a.absinfo.maximum = ymax; ioctl(fd, UI_ABS_SETUP, &a);
  struct uinput_setup s;
  memset(&s, 0, sizeof s);
  s.id.bustype = BUS_VIRTUAL; s.id.vendor = 0x6762; s.id.product = 0x0001; s.id.version = 1;
  snprintf(s.name, sizeof s.name, "gbOS VM Touch");
  if (ioctl(fd, UI_DEV_SETUP, &s) < 0 || ioctl(fd, UI_DEV_CREATE) < 0) { logf_("touch create: %s", strerror(errno)); close(fd); return -1; }
  logf_("created gbOS VM Touch (x %d..%d, y %d..%d)", xmin, xmax, ymin, ymax);
  return fd;
}

static int make_kbd(void) {
  int fd = uinput_open();
  if (fd < 0) return -1;
  ioctl(fd, UI_SET_EVBIT, EV_KEY); ioctl(fd, UI_SET_EVBIT, EV_SYN); ioctl(fd, UI_SET_EVBIT, EV_REP);
  for (int k = 1; k < 0x2ff; k++) if (k < BTN_MISC || k >= KEY_OK) ioctl(fd, UI_SET_KEYBIT, k);
  struct uinput_setup s;
  memset(&s, 0, sizeof s);
  s.id.bustype = BUS_USB; s.id.vendor = 0x6762; s.id.product = 0x0002; s.id.version = 1;
  snprintf(s.name, sizeof s.name, "gbOS VM Keyboard");
  if (ioctl(fd, UI_DEV_SETUP, &s) < 0 || ioctl(fd, UI_DEV_CREATE) < 0) { logf_("kbd create: %s", strerror(errno)); close(fd); return -1; }
  logf_("created gbOS VM Keyboard");
  return fd;
}

static int known(const char *p) {
  for (int i = 0; i < nsrc; i++) if (!strcmp(srcs[i].path, p)) return 1;
  return 0;
}

static int classify(int fd, const char *name) {
  unsigned long ev[BITS(EV_MAX + 1)] = {0}, abs[BITS(ABS_MAX + 1)] = {0}, key[BITS(KEY_MAX + 1)] = {0};
  ioctl(fd, EVIOCGBIT(0, sizeof ev), ev);
  ioctl(fd, EVIOCGBIT(EV_ABS, sizeof abs), abs);
  ioctl(fd, EVIOCGBIT(EV_KEY, sizeof key), key);
  if (!strncmp(name, "gbOS VM", 7)) return T_NONE;
  // Only QEMU's own absolute pointers (USB tablet, virtio tablet): an absolute mouse created by an app (a remote-desktop server's
  // uinput device, say) must stay a mouse, or Android shows no cursor for it.
  if (TEST(EV_ABS, ev) && TEST(ABS_X, abs) && TEST(ABS_Y, abs) && !TEST(BTN_TOUCH, key) && TEST(BTN_LEFT, key)
      && !TEST(ABS_MT_POSITION_X, abs) && strstr(name, "QEMU")) return T_TABLET;
  if (TEST(EV_KEY, ev) && TEST(KEY_A, key) && TEST(KEY_ENTER, key)
      && (strstr(name, "AT Translated Set 2") || strstr(name, "QEMU"))) return T_KBD;
  return T_NONE;
}

static void scan(void) {
  DIR *d = opendir("/dev/input");
  if (!d) return;
  struct dirent *e;
  while ((e = readdir(d)) && nsrc < MAXDEV) {
    if (strncmp(e->d_name, "event", 5)) continue;
    char p[64];
    snprintf(p, sizeof p, "/dev/input/%s", e->d_name);
    if (known(p)) continue;
    int fd = open(p, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) continue;
    char name[128] = "";
    ioctl(fd, EVIOCGNAME(sizeof name - 1), name);
    int t = classify(fd, name);
    if (t == T_NONE) { close(fd); continue; }
    if (t == T_TABLET) {
      struct input_absinfo ai;
      if (!ioctl(fd, EVIOCGABS(ABS_X), &ai)) { xmin = ai.minimum; xmax = ai.maximum; }
      if (!ioctl(fd, EVIOCGABS(ABS_Y), &ai)) { ymin = ai.minimum; ymax = ai.maximum; }
      if (touch_fd < 0) touch_fd = make_touch();
      if (touch_fd < 0) { close(fd); continue; }
    } else {
      if (kbd_fd < 0) kbd_fd = make_kbd();
      if (kbd_fd < 0) { close(fd); continue; }
    }
    if (ioctl(fd, EVIOCGRAB, 1) < 0) logf_("grab %s: %s", p, strerror(errno));
    srcs[nsrc].fd = fd; srcs[nsrc].type = t; snprintf(srcs[nsrc].path, sizeof srcs[nsrc].path, "%s", p); nsrc++;
    logf_("%s \"%s\" -> %s", p, name, t == T_TABLET ? "touch" : "keyboard");
  }
  closedir(d);
}

static void drop(int i) {
  logf_("%s gone", srcs[i].path);
  close(srcs[i].fd);
  srcs[i] = srcs[--nsrc];
}

static void key_tap(int code) {
  emit(kbd_fd < 0 ? (kbd_fd = make_kbd()) : kbd_fd, EV_KEY, code, 1); syn(kbd_fd);
  emit(kbd_fd, EV_KEY, code, 0); syn(kbd_fd);
}

static void wheel(int v) {  // swipe 1/12 of the screen height per notch, from the cursor
  if (touching) return;
  int step = (ymax - ymin) / 12, y = cy;
  struct timespec ts = {0, 8000000};
  emit(touch_fd, EV_ABS, ABS_X, cx); emit(touch_fd, EV_ABS, ABS_Y, y);
  emit(touch_fd, EV_KEY, BTN_TOOL_FINGER, 1); emit(touch_fd, EV_KEY, BTN_TOUCH, 1); syn(touch_fd);
  for (int i = 1; i <= 6; i++) {
    int ny = y + v * step * i / 6;
    if (ny < ymin) ny = ymin;
    if (ny > ymax) ny = ymax;
    nanosleep(&ts, NULL);
    emit(touch_fd, EV_ABS, ABS_Y, ny); syn(touch_fd);
  }
  nanosleep(&ts, NULL);
  emit(touch_fd, EV_KEY, BTN_TOUCH, 0); emit(touch_fd, EV_KEY, BTN_TOOL_FINGER, 0); syn(touch_fd);
  emit(touch_fd, EV_ABS, ABS_Y, cy); syn(touch_fd);
}

static void tablet_event(struct input_event *ev) {
  if (ev->type == EV_ABS && ev->code == ABS_X) { cx = ev->value; emit(touch_fd, EV_ABS, ABS_X, cx); }
  else if (ev->type == EV_ABS && ev->code == ABS_Y) { cy = ev->value; emit(touch_fd, EV_ABS, ABS_Y, cy); }
  else if (ev->type == EV_KEY && ev->code == BTN_LEFT) {
    touching = ev->value != 0;
    emit(touch_fd, EV_KEY, BTN_TOOL_FINGER, touching); emit(touch_fd, EV_KEY, BTN_TOUCH, touching);
  } else if (ev->type == EV_KEY && ev->code == BTN_RIGHT && ev->value == 1) key_tap(KEY_BACK);
  else if (ev->type == EV_KEY && ev->code == BTN_MIDDLE && ev->value == 1) key_tap(KEY_HOMEPAGE);
  else if (ev->type == EV_REL && ev->code == REL_WHEEL && ev->value) wheel(ev->value > 0 ? 1 : -1);
  else if (ev->type == EV_SYN && ev->code == SYN_REPORT) syn(touch_fd);
}

int main(void) {
  logf_("gbos_vminput started");
  time_t last = 0;
  for (;;) {
    time_t now = time(NULL);
    if (now - last >= 2) { scan(); last = now; }
    struct pollfd p[MAXDEV];
    for (int i = 0; i < nsrc; i++) { p[i].fd = srcs[i].fd; p[i].events = POLLIN; p[i].revents = 0; }
    if (poll(p, nsrc, 2000) <= 0) continue;
    for (int i = nsrc - 1; i >= 0; i--) {
      if (p[i].revents & (POLLERR | POLLHUP | POLLNVAL)) { drop(i); continue; }
      if (!(p[i].revents & POLLIN)) continue;
      struct input_event ev[64];
      ssize_t n = read(srcs[i].fd, ev, sizeof ev);
      if (n < 0) { if (errno != EAGAIN) drop(i); continue; }
      for (size_t j = 0; j < (size_t)n / sizeof ev[0]; j++) {
        if (srcs[i].type == T_TABLET) tablet_event(&ev[j]);
        else if (ev[j].type == EV_KEY || ev[j].type == EV_SYN)
          emit(kbd_fd, ev[j].type, ev[j].code, ev[j].value);
      }
    }
  }
}
