# NWP-20270104-01: pin install-time dex2oat to the lynx little cores. Backlog row "The Auto sweep and the after-gate
# restore run at full priority and make the phone hot and slow". endospore.mk inherits this file by TARGET_PRODUCT.
# CPU topology, read 2026-12-20 from issue reports' cpu_capacity (NWP-20270102-23):
#   little cpu0-3 capacity 158, mid cpu4-5 763, big cpu6-7 1024 (GS201).
# The cpu-set covers every compile that the boot-, background- and restore- properties do not cover.
# THE BUILD HOST MUST VERIFY, on a lynx image built with this file:
#   `grep dalvik.vm.dex2oat-cpu-set out/target/product/lynx/product/etc/build.prop` reads 0,1,2,3, and an issue
#   report's dex2oat_props shows dalvik.vm.dex2oat-cpu-set=0,1,2,3.
PRODUCT_PRODUCT_PROPERTIES += \
    dalvik.vm.dex2oat-cpu-set=0,1,2,3
