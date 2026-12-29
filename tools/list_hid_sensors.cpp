// What the sensor driver (sensors/trogdor) makes of this machine's IIO devices. For tools/test_surface_tablet_qemu.py.
#include "hid_iio_support.h"
#include "iio_utils.h"

#include <cstdio>

using namespace android::hardware::sensors::V2_1::subhal::implementation;

int main() {
    std::vector<iio_device_data> sensors;
    printf("PROFILE %d\n", hasHidProfile());
    load_iio_devices("/sys/bus/iio/devices/", &sensors,
                     [](iio_device_data* s) { return isHidMotionSensor(s->name); }, hasHidProfile());
    for (auto& s : sensors) {
        const int err = scan_elements(s.sysfspath, &s);
        printf("SENSOR %s layout %d rate %g scale %g\n", s.name.c_str(),
               !err && valid_hid_scan_layout(s), s.sampling_freq_avl.at(0), s.scale);
    }
}
