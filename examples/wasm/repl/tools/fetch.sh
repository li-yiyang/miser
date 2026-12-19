#!/bin/sh
# Pinned sources for the editor only. Keep downloaded archives for rebuilds.
set -eu
mkdir -p build/deps
cd build/deps
fetch() {
    file=$1.tgz
    if [ ! -f "$file" ]; then
        curl -fLsS --retry 2 "$2" -o "$file.tmp"
        mv "$file.tmp" "$file"
    fi
    printf '%s  %s\n' "$3" "$file" | shasum -a 256 -c -
    tar xzf "$file"
}
ql() {
    name=$1-$(echo "$2" | tr -d -)-git
    fetch "$name" "https://beta.quicklisp.org/archive/$1/$2/$name.tgz" "$3"
}
ql acclimation 2024-10-12 d6a78badf0e7b0f5305cd12c04a9a8b48785f0a315973b44d7cf9e65fa9b4943
ql alexandria 2024-10-12 dcdfc5bac229a952358dfe661f0860e8a02480e406d0d95dee4300cdc3d45b31
ql clump 2016-08-25 342f197960fff1aa3c38d15d9d8011c39fd8fe54e44e186d14255e3a79edcfd6
ql cluffer 2024-10-12 0f7de9451750d99980896da4040e3429a234a09a7410e9014f6ced0ab7b41a9e
ql utilities.print-items 2022-11-06 4af137e2cd34a48e203502c3b7c95552e54788a6bc7fe118d4674a52f0cfdbdb
fetch text.editing https://codeload.github.com/scymtym/text.editing/tar.gz/f514eec02e1ee52b4d77eed06aa13896853252ec 06cb29734778c6ff1182365fa85f22c6b1faa8a04c3dd5bb98cd9706a9436e66
fetch second-climacs https://codeload.github.com/robert-strandh/Second-Climacs/tar.gz/6cf7c3d53c8d6fcaea3241f14081ff8656fdca99 7b3b97033e029146543e86772ffe6fb66ce9c8b87e5974804ed3f6fbbe26fb92

ql concrete-syntax-tree 2025-06-22 8777c13396c3ea24154909b6424beb3043e6a9483f39e4d32b6e161393e5d969
ql eclector 2025-06-22 a709ab7b0360631d752f30e9485668ee53075f771144c705b681bcbd1dab8355
ql flexichain 2020-12-20 4fff2a2235da5361a3c272edab1f7207922d32bc706b8da78eaca1489e0c3b1e
ql spell 2019-03-07 1cda897ca4fae1b8a3ecb8da086b87d2e71e53ab2cceb0fb9444ebeb3a7b4576
fetch trivial-gray-streams https://codeload.github.com/trivial-gray-streams/trivial-gray-streams/tar.gz/257d73ec36958beb7d49eba5567d5409827197b7 b0c05448010e9411b913b8cfca44072ffd6a8b0f05427239e8f0bf4459c7a4b7
fetch trivial-garbage https://codeload.github.com/trivial-garbage/trivial-garbage/tar.gz/f0663f7b0c900ed78ac19f6db306e7c6cac999fd 1aacfca8bb82a6e50f8de03b1fb8c98f4caad1f89af000d4ce8618f90c8253b6
fetch incrementalist https://codeload.github.com/s-expressionists/incrementalist/tar.gz/60d23db9a518ca5a67c2ddfb1d5363ad2b3a96c5 7c8d7cd8b709d95c5fad359f7c231140d5f3f0a7906cb3845f88ee327ce9a6d0

for lib in trivial-gray-streams trivial-garbage; do
    patch -d "$lib"-*/ -p1 < "../../../../../tests/bench/deps/$lib/miser.patch"
done
# Eclector only uses CLASS-SLOTS and SLOT-DEFINITION-NAME, both native.
perl -pi -e 's/"closer-mop"//; s/closer-mop:/miser-mop:/g' \
    eclector-*/eclector.asd eclector-*/code/reader/labeled-objects.lisp

# Supply the packed dictionary from tools/sources.lisp, not ASDF at read time.
perl -ni -e 'print unless 3 .. 4' spell-*/english.lisp

# :CLASS is not accepted by every CLONE-CURSOR method. PERFORM takes
# positional arguments; its search methods only pass through :WRAP-AROUND.
patch -d text.editing-*/ -p1 < ../../tools/text.editing.patch
patch -d Incrementalist-*/ -p1 < ../../tools/incrementalist.patch
