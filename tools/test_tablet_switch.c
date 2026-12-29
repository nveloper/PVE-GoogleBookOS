// The state decisions of tabletsw/tablet-switch.c, without devices (tools/test_tablet_switch.sh runs it; the devices are in
// tools/test_surface_tablet_qemu.py).
#define TABLET_SWITCH_TEST
#include "../tabletsw/tablet-switch.c"
#include <assert.h>

static struct decision d;
static long long t;
static int wait_ms;

static int step(int ms, int attached, int folded, int lid) {
  t += ms;
  return decide(&d, attached, folded, lid, t, &wait_ms);
}
static void start(int attached, int folded, int lid, int expect) {
  d = (struct decision){-1, -1, 0};
  assert(step(0, attached, folded, lid) == 1 && d.current == expect && wait_ms == -1);   // at once
  assert(step(5, attached, folded, lid) == 0 && wait_ms == -1);
}

int main(void) {
  start(0, 0, 0, DETACHED);
  start(1, 1, 0, FOLDED);
  start(1, 0, 0, ATTACHED);
  start(1, 1, 1, ATTACHED);   // started with the cover closed

  // Detaching counts after 2 s; attaching almost at once.
  start(1, 0, 0, ATTACHED);
  assert(step(0, 0, 0, 0) == 0 && wait_ms == DELAY_DETACHED);
  assert(step(500, 0, 0, 0) == 0 && wait_ms == DELAY_DETACHED - 500);
  assert(step(1500, 0, 0, 0) == 1 && d.current == DETACHED && wait_ms == -1);
  assert(step(0, 1, 0, 0) == 0 && wait_ms == DELAY_LAPTOP);
  assert(step(150, 1, 0, 0) == 1 && d.current == ATTACHED);

  // A wake-up: the cover's USB device goes and comes back within the 2 s. Android hears nothing, and the next one starts anew.
  assert(step(0, 0, 0, 0) == 0);
  assert(step(1900, 1, 0, 0) == 0 && wait_ms == -1);
  assert(step(200, 0, 0, 0) == 0 && wait_ms == DELAY_DETACHED);
  assert(step(1900, 1, 0, 0) == 0 && d.current == ATTACHED);

  // Folding back and forth.
  assert(step(0, 1, 1, 0) == 0 && wait_ms == DELAY_FOLDED);
  assert(step(700, 1, 1, 0) == 1 && d.current == FOLDED);
  assert(step(0, 1, 0, 0) == 0 && step(150, 1, 0, 0) == 1 && d.current == ATTACHED);

  // Closing: the cover's switch, then the lid's; opening in either order. Never a tablet, however long it stays closed.
  assert(step(0, 1, 1, 0) == 0);
  assert(step(300, 1, 1, 1) == 0 && wait_ms == -1);
  assert(step(3600000, 1, 1, 1) == 0 && d.current == ATTACHED);
  assert(step(0, 1, 1, 0) == 0 && wait_ms == DELAY_FOLDED);   // the lid's first
  assert(step(400, 1, 0, 0) == 0 && wait_ms == -1 && d.current == ATTACHED);
  // Attached in the closed position: laptop, so that Android sees the lid closed.
  start(0, 0, 0, DETACHED);
  assert(step(0, 1, 1, 1) == 0 && step(150, 1, 1, 1) == 1 && d.current == ATTACHED);
  // Taken off while folded back: both are tablet, but the state file changes.
  start(1, 1, 0, FOLDED);
  assert(step(0, 0, 0, 0) == 0 && step(2000, 0, 0, 0) == 1 && d.current == DETACHED);

  // The position in the cover's descriptor.
  int bit = -1;
  const unsigned char plain[] = {0x06, 0x05, 0xff, 0x09, 0x50, 0xa1, 0x01, 0x85, 0x20, 0x09, 0x72, 0x15, 0x00, 0x26, 0xff, 0x00,
                                 0x75, 0x08, 0x95, 0x01, 0x81, 0x02, 0xc0};
  assert(find_position(plain, sizeof plain, &bit) == 0x20 && bit == 0);
  for (int n = 0; n < 22; n++) assert(find_position(plain, n, &bit) == -1);   // cut short: never read beyond the end
  // Behind another report, a feature of the same report, two bytes of something else and a usage before it; long form of the usage.
  const unsigned char mixed[] = {0x05, 0x01, 0x09, 0x06, 0xa1, 0x01, 0x85, 0x01, 0x75, 0x08, 0x95, 0x07, 0x81, 0x02, 0xc0,
                                 0x06, 0x05, 0xff, 0x09, 0x50, 0xa1, 0x01, 0x85, 0x0b, 0x09, 0x72, 0x75, 0x08, 0x95, 0x04, 0xb1, 0x02,
                                 0x09, 0x70, 0x95, 0x02, 0x81, 0x02, 0x09, 0x71, 0x0b, 0x72, 0x00, 0x05, 0xff, 0x81, 0x02, 0xc0};
  assert(find_position(mixed, sizeof mixed, &bit) == 0x0b && bit == 24);
  assert(find_position(mixed, 40, &bit) == -1);

  const struct input_id cover = {BUS_USB, 0x045e, 0x07e8, 0x111}, known = {BUS_USB, 0x045e, 0x09c0, 0x111},
                        blue = {BUS_BLUETOOTH, 0x045e, 0x0917, 1}, mouse = {BUS_USB, 0x045e, 0x0745, 1},
                        other = {BUS_USB, 0x046d, 0xc31c, 1};
  assert(is_cover(&cover, "Microsoft Surface Type Cover Keyboard"));
  assert(is_cover(&cover, "Microsoft Surface Type Cover Touchpad"));
  assert(is_cover(&cover, "Microsoft Surface Keyboard"));
  assert(is_cover(&known, "whatever"));
  assert(!is_cover(&blue, "Microsoft Surface Keyboard"));   // a Bluetooth keyboard on the desk is not a cover
  assert(!is_cover(&mouse, "Microsoft Microsoft Nano Transceiver v2.0 Keyboard"));
  assert(!is_cover(&other, "Logitech USB Keyboard"));
  puts("TABLET_SWITCH_TEST_PASS");
  return 0;
}
