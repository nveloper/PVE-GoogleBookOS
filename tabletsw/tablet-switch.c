// tablet-switch: tells Android when a Surface with a detachable keyboard cover is used as a tablet.
//
//   tablet-switch [STATE_FILE]
//
// Google's desktop Android is in tablet state (auto-rotation, docs/surface-pro-5.md) while SW_TABLET_MODE is on and in laptop state
// (landscape only) otherwise. On these machines the only such switch is inside the Type Cover, and it covers less than it seems:
//   cover detached      the switch disappears with the cover, so Android stays in laptop state;
//   cover folded back   on (kernel/surface_patch/0003-surface-typecover.patch; only the 2017 cover, 045e:09c0, has it);
//   cover closed        on too (although the cover itself knows the difference), which keeps Android from ever seeing the lid as closed (DesktopDeviceStateProvider ignores the lid
//                       in tablet mode).
// This program creates its own switch, on while no cover is attached or the cover is folded back. Android ignores the cover's
// (usb/hook.sh adds it to excluded-input-devices.xml; EVIOCGRAB here is for a cover with another name), so it sees one source. A closed
// cover (its switch and the lid switch both on) is laptop state.
//
// The cover's switch only learns of movements. The position in which the cover is attached is lost: the driver asks for it while it is
// still starting, and the kernel drops the answer (hid_input_report: -EBUSY). So this program asks again (hidraw) and corrects the
// switch, after the cover appeared and when the lid opens: the cover may have moved while the machine slept. It also asks when the
// switch moves, to tell closed from folded back: the lid opens a little before the cover's keys are up.
//
// STATE_FILE gets one word, for usb/tablet_mode.sh: "detached", "folded" or "attached". Logs to stdout.
// Everything is event driven: inotify for devices that come and go, poll for the two switches.
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/hidraw.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <poll.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <time.h>
#include <unistd.h>

#define INPUT_DIR "/dev/input"
#define SWITCH_NAME "gbOS Tablet Mode Switch"

// A new state must hold this long (ms) before Android hears of it. Detached: the cover's USB device may go away and come back when
// the machine wakes up. Folded: closing or opening the cover moves the cover's switch and the lid switch, not at the same moment.
#define DELAY_DETACHED 2000
#define DELAY_FOLDED 700
#define DELAY_LAPTOP 150
#define ASK_AGAIN 1000   // while the cover says that it is closed and the lid says open

#define POSITION_KEYS_UP 0x22   // as in the driver; others: 0x33 folded back, 0x43 the same upside down
#define POSITION_CLOSED 0x13

enum { DETACHED, FOLDED, ATTACHED };
static const char *const state_name[] = {"detached", "folded", "attached"};

struct decision { int current, wanted; long long since; };

// What the devices say -> the state to report. current is what Android was told last; -1 at the start: no delay then.
// Returns 1 when current changed. *wait_ms: when to call again if nothing happens (-1: never).
static int decide(struct decision *d, int attached, int folded, int lid_closed, long long now_ms, int *wait_ms) {
  static const int delay[] = {DELAY_DETACHED, DELAY_FOLDED, DELAY_LAPTOP};
  int want = !attached ? DETACHED : folded && !lid_closed ? FOLDED : ATTACHED;
  *wait_ms = -1;
  if (want == d->current) { d->wanted = want; return 0; }
  if (d->current != -1) {
    if (want != d->wanted) { d->wanted = want; d->since = now_ms; }
    long long left = d->since + delay[want] - now_ms;
    if (left > 0) { *wait_ms = (int)left; return 0; }
  }
  d->current = d->wanted = want;
  return 1;
}

// Type Covers call themselves "Microsoft Surface Type Cover ..." or "Microsoft Surface ... Keyboard" (libinput matches the same names).
// The ids are the ones that older kernels listed in hid-ids.h, for covers that report another name.
static int is_cover(const struct input_id *id, const char *name) {
  static const unsigned short ids[] = {0x07a7, 0x07a9, 0x07da, 0x07dc, 0x07dd, 0x07de, 0x07e2, 0x09c0};
  if (id->bustype != BUS_USB || id->vendor != 0x045e) return 0;
  for (unsigned i = 0; i < sizeof ids / sizeof *ids; i++) if (id->product == ids[i]) return 1;
  return strstr(name, "Microsoft Surface ") && (strstr(name, "Cover") || strstr(name, "Keyboard"));
}

// Where the cover's HID report descriptor (rd) puts the position (usage ff050072, 8 bits; 0x22 = keys up, as in the driver).
// Returns the input report's id, or -1; *bit: where the value starts after the id byte.
static int find_position(const unsigned char *rd, int n, int *bit) {
  static unsigned bits[256];
  unsigned page = 0, id = 0, size = 0, count = 0, usage[16], nu = 0;
  memset(bits, 0, sizeof bits);
  for (int i = 0; i < n;) {
    int len = (rd[i] & 3) == 3 ? 4 : rd[i] & 3, item = rd[i] & 0xfc;
    unsigned v = 0;
    if (i + len >= n + (len == 0)) return -1;
    for (int k = 0; k < len; k++) v |= (unsigned)rd[i + 1 + k] << 8 * k;
    i += 1 + len;
    switch (item) {
      case 0x04: page = v; break;
      case 0x74: size = v; break;
      case 0x84: id = v & 0xff; break;
      case 0x94: count = v; break;
      case 0x08: if (nu < 16) usage[nu++] = len == 4 ? v : page << 16 | v; break;
      case 0x80:   // input
        for (unsigned k = 0; k < nu && k < count; k++) if (usage[k] == 0xff050072) { *bit = bits[id] + k * size; return id; }
        bits[id] += size * count;   // fall through
      case 0x90: case 0xa0: case 0xb0: case 0xc0: nu = 0;
    }
  }
  return -1;
}

#ifndef TABLET_SWITCH_TEST
static void log_(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void log_(const char *fmt, ...) {
  char stamp[32] = "";
  time_t t = time(NULL);
  struct tm tm;
  if (localtime_r(&t, &tm)) strftime(stamp, sizeof stamp, "%m-%d %H:%M:%S", &tm);
  printf("%s ", stamp);
  va_list ap;
  va_start(ap, fmt);
  vprintf(fmt, ap);
  va_end(ap);
  putchar('\n');
  fflush(stdout);
}

static long long now_ms(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);   // stands still in suspend, so a delay is never used up by sleeping
  return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

#define MAXSW 8
struct sw { int fd, code; char node[NAME_MAX + 1]; };   // the switches in use: SW_LID of the lid, SW_TABLET_MODE of the cover
static struct sw sws[MAXSW];
static int nsw;
static int attached;
static int position;   // the cover's last answer, or -1

static int switch_on(int fd, int code) {
  unsigned long bits[SW_CNT / (8 * sizeof(long)) + 1] = {0};
  if (ioctl(fd, EVIOCGSW(sizeof bits), bits) < 0) return 0;
  return bits[code / (8 * sizeof(long))] >> (code % (8 * sizeof(long))) & 1;
}
static int has_switch(int fd, int code) {
  unsigned long ev[EV_CNT / (8 * sizeof(long)) + 1] = {0}, sw[SW_CNT / (8 * sizeof(long)) + 1] = {0};
  if (ioctl(fd, EVIOCGBIT(0, sizeof ev), ev) < 0 || !(ev[0] >> EV_SW & 1)) return 0;
  if (ioctl(fd, EVIOCGBIT(EV_SW, sizeof sw), sw) < 0) return 0;
  return sw[code / (8 * sizeof(long))] >> (code % (8 * sizeof(long))) & 1;
}
static int any_on(int code) {
  for (int i = 0; i < nsw; i++) if (sws[i].code == code && switch_on(sws[i].fd, code)) return 1;
  return 0;
}

// Ask the cover for its position and correct its switch (see the top). Writing works although it is grabbed: by this very fd.
// tries: how often to look for the hidraw node, which comes a little later than the switch's.
static void ask_position(const struct sw *s, int tries) {
  char path[PATH_MAX], raw[NAME_MAX + 1] = "";
  unsigned char rd[HID_MAX_DESCRIPTOR_SIZE], b[256];
  int bit, id, fd = -1, n = 0;
  position = -1;
  snprintf(path, sizeof path, "/sys/class/input/%s/device/device/report_descriptor", s->node);
  FILE *f = fopen(path, "r");
  if (f) { n = fread(rd, 1, sizeof rd, f); fclose(f); }
  if (!n && tries == 1) return;   // the cover is being taken off
  if ((id = find_position(rd, n, &bit)) < 0 || bit / 8 + 2 >= (int)sizeof b) { log_("%s: no position in the descriptor (%d bytes)", s->node, n); return; }
  snprintf(path, sizeof path, "/sys/class/input/%s/device/device/hidraw", s->node);
  for (int i = 0; i < tries && fd < 0; i++) {
    if (i) usleep(100 * 1000);
    DIR *dir = opendir(path);
    for (struct dirent *e; dir && (e = readdir(dir));) if (!strncmp(e->d_name, "hidraw", 6)) snprintf(raw, sizeof raw, "%s", e->d_name);
    if (dir) closedir(dir);
    if (!*raw) continue;
    char node[NAME_MAX + 8];
    snprintf(node, sizeof node, "/dev/%s", raw);
    fd = open(node, O_RDWR | O_CLOEXEC);
  }
  // Again after each correction: a cover that moved while it answered has told the driver the new position already.
  for (int i = 0; i < 5; i++) {
    memset(b, 0, sizeof b);
    b[0] = id;
    n = fd < 0 ? -1 : ioctl(fd, HIDIOCGINPUT(sizeof b), b);
    if (n < bit / 8 + 2) {
      log_("cannot ask the cover for its position (%s): %s", *raw ? raw : "no hidraw", n < 0 ? strerror(errno) : "short answer");
      position = -1;
      break;
    }
    position = (b[1 + bit / 8] | b[2 + bit / 8] << 8) >> bit % 8 & 0xff;
    int on = position != POSITION_KEYS_UP;
    if (switch_on(s->fd, SW_TABLET_MODE) == on) break;
    struct input_event ev[2];
    memset(ev, 0, sizeof ev);
    ev[0].type = EV_SW; ev[0].code = SW_TABLET_MODE; ev[0].value = on;
    ev[1].type = EV_SYN;
    if (write(s->fd, ev, sizeof ev) != sizeof ev) { log_("cannot correct the cover's switch: %s", strerror(errno)); break; }
    log_("the cover says 0x%02x: its switch corrected to %d", position, on);
  }
  if (fd >= 0) close(fd);
}

static void drop(int i) {
  close(sws[i].fd);
  sws[i] = sws[--nsw];
}

// Look at every input device: is a cover there, and which switches are there to watch?
static void scan(void) {
  int found = 0;
  char seen[96] = "";
  for (int i = nsw - 1; i >= 0; i--) {   // forget switches whose device is gone, even if its number was given to another one
    struct input_id id;
    if (ioctl(sws[i].fd, EVIOCGID, &id) < 0) drop(i);
  }
  DIR *dir = opendir(INPUT_DIR);
  if (!dir) { log_("%s: %s", INPUT_DIR, strerror(errno)); return; }
  for (struct dirent *e; (e = readdir(dir));) {
    if (strncmp(e->d_name, "event", 5)) continue;
    char path[300], name[80] = "";
    struct input_id id;
    snprintf(path, sizeof path, INPUT_DIR "/%s", e->d_name);
    int fd = open(path, O_RDWR | O_NONBLOCK | O_CLOEXEC), code = -1;
    if (fd < 0) continue;
    if (ioctl(fd, EVIOCGID, &id) < 0 || ioctl(fd, EVIOCGNAME(sizeof name - 1), name) < 0) { close(fd); continue; }
    if (is_cover(&id, name)) {
      found = 1;
      if (!*seen) snprintf(seen, sizeof seen, "%s (%04x:%04x)", name, id.vendor, id.product);
      if (has_switch(fd, SW_TABLET_MODE)) code = SW_TABLET_MODE;
    } else if (has_switch(fd, SW_LID)) {
      code = SW_LID;
    }
    for (int i = 0; code >= 0 && i < nsw; i++) if (!strcmp(sws[i].node, e->d_name)) code = -1;   // already watched
    if (code < 0 || nsw == MAXSW) { close(fd); continue; }
    if (code == SW_TABLET_MODE && ioctl(fd, EVIOCGRAB, 1) < 0) log_("cannot take the switch of %s: %s", name, strerror(errno));
    snprintf(sws[nsw].node, sizeof sws[nsw].node, "%s", e->d_name);
    sws[nsw].code = code;
    sws[nsw++].fd = fd;
    log_("watching %s: %s (%s)", e->d_name, code == SW_LID ? "lid" : "cover folded or closed", name);
    if (code == SW_TABLET_MODE) ask_position(&sws[nsw - 1], 10);
  }
  closedir(dir);
  if (found && !attached) log_("cover there: %s", seen);
  if (!found && attached) log_("cover gone");
  attached = found;
}

static int make_switch(void) {
  int fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK | O_CLOEXEC);
  struct uinput_setup s;
  memset(&s, 0, sizeof s);
  s.id.bustype = BUS_VIRTUAL; s.id.vendor = 0x6762; s.id.product = 0x0002; s.id.version = 1;
  snprintf(s.name, sizeof s.name, SWITCH_NAME);
  if (fd < 0 || ioctl(fd, UI_SET_EVBIT, EV_SW) < 0 || ioctl(fd, UI_SET_SWBIT, SW_TABLET_MODE) < 0 ||
      ioctl(fd, UI_DEV_SETUP, &s) < 0 || ioctl(fd, UI_DEV_CREATE) < 0) {
    log_("cannot create the switch: %s", strerror(errno));
    exit(1);
  }
  return fd;
}

static void report(int fd, const char *file, int state) {
  log_("%s: %s", state_name[state], state != ATTACHED ? "tablet" : "laptop");
  if (file) {   // first the file: the event wakes up tablet_mode.sh, which reads it
    FILE *f = fopen(file, "w");
    if (!f || fprintf(f, "%s\n", state_name[state]) < 0) log_("%s: %s", file, strerror(errno));
    if (f) fclose(f);
  }
  struct input_event ev[2];
  memset(ev, 0, sizeof ev);
  ev[0].type = EV_SW; ev[0].code = SW_TABLET_MODE; ev[0].value = state != ATTACHED;
  ev[1].type = EV_SYN; ev[1].code = SYN_REPORT;
  if (write(fd, ev, sizeof ev) != sizeof ev) log_("cannot set the switch: %s", strerror(errno));
}

int main(int argc, char **argv) {
  const char *file = argc > 1 ? argv[1] : NULL;
  struct decision d = {-1, -1, 0};
  int ino = inotify_init1(IN_NONBLOCK | IN_CLOEXEC), out = make_switch(), wait_ms;
  // IN_ATTRIB: the node may only become readable after it appeared.
  if (ino < 0 || inotify_add_watch(ino, INPUT_DIR, IN_CREATE | IN_DELETE | IN_ATTRIB) < 0) {
    log_("%s: %s", INPUT_DIR, strerror(errno));
    return 1;
  }
  sleep(2);   // Android must have opened the new switch before it moves, or it would miss that (when started after Android)
  scan();
  if (!attached) log_("no cover");
  for (;;) {
    int on = any_on(SW_TABLET_MODE), lid = any_on(SW_LID), closed = on && position == POSITION_CLOSED;
    if (decide(&d, attached, on && !closed, lid, now_ms(), &wait_ms)) report(out, file, d.current);
    int again = closed && !lid;
    if (again && (wait_ms < 0 || wait_ms > ASK_AGAIN)) wait_ms = ASK_AGAIN;
    struct pollfd p[MAXSW + 1] = {{.fd = ino, .events = POLLIN}};
    for (int i = 0; i < nsw; i++) p[i + 1] = (struct pollfd){.fd = sws[i].fd, .events = POLLIN};
    int n = nsw;
    int ready = poll(p, n + 1, wait_ms);
    if (ready < 0 && errno != EINTR) { log_("poll: %s", strerror(errno)); return 1; }
    int rescan = p[0].revents != 0, ask = again && ready == 0;
    char buf[4096];
    for (int i = 0; i < n; i++) {
      if (!p[i + 1].revents) continue;
      ssize_t r;
      while ((r = read(p[i + 1].fd, buf, sizeof buf)) > 0) {}
      if ((r < 0 && errno != EAGAIN) || p[i + 1].revents & (POLLHUP | POLLERR)) rescan = 1;
      else if (sws[i].code == SW_TABLET_MODE || !switch_on(sws[i].fd, SW_LID)) ask = 1;
    }
    for (int i = 0; ask && !rescan && i < nsw; i++) if (sws[i].code == SW_TABLET_MODE) ask_position(&sws[i], 1);
    if (rescan) {
      usleep(100 * 1000);   // a cover is several input devices; let them all come
      while (read(ino, buf, sizeof buf) > 0) {}
      scan();
    }
  }
}
#endif
