#!/bin/sh
# target-files-path.sh -- where `m target-files-package` leaves the target-files zip (NWP-20261224-34). Sourced by
# build-device.sh and sign-release.sh; one rule, so what was asserted on is what gets signed.
#
# Since Android 17 QPR2 (GrapheneOS 2026120400) the Pixels build with Soong alone, and the zip is a Soong output, no longer
# under target/product/<dev>/obj/PACKAGING. The test is GrapheneOS's own (script/finalize.sh): a combined ninja file that
# does not include a Kati build file is a Soong-only build. finalize.sh copies the same file into releases/.
#
#   nowhere_target_files <absolute out dir> <device>   prints the path, whether or not a zip is there yet;
#                                                      returns 1, printing nothing, when more than one zip matches
nowhere_target_files() {
  _tf_ninja="$1/combined-$2.ninja"
  if [ ! -f "$_tf_ninja" ] || grep -q "^subninja .*/build-$2\.ninja\$" "$_tf_ninja"; then
    printf '%s\n' "$1/target/product/$2/obj/PACKAGING/target_files_intermediates/$2-target_files.zip"; return 0
  fi
  # The variant folder's name depends on the phone's CPU.
  set -- "$1/soong/.intermediates/build/soong/fsgen/$2_generated_device"/*/target_files.zip
  if [ $# -ne 1 ]; then echo "more than one target-files zip: $*" >&2; return 1; fi
  printf '%s\n' "$1"
}
