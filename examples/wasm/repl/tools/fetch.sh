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

# :CLASS is not accepted by every CLONE-CURSOR method. PERFORM takes
# positional arguments; its search methods only pass through :WRAP-AROUND.
patch -d text.editing-*/ -p1 < ../../tools/text.editing.patch
