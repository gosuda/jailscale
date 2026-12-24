#!/usr/bin/env sh
# Regression test for the wrapper's distribution checksum path (#291). The failure was not a bad
# Maven artifact: the pin was checked against Maven Central and is correct. The wrapper used the
# checksum-file format's two-space text-mode marker for a binary zip, which a Windows coreutils
# build can honor as CRLF translation. This test drives the real mvnw with a fake wget and a
# payload containing CRLF bytes, so accepting the correct digest and rejecting a wrong one are
# both observable before extraction is reached.
set -eu

if [ "${1:-}" != "--self-test" ]; then
    echo "usage: tools/mvnw-checksum.sh --self-test" >&2
    exit 2
fi

real_sha256sum=$(command -v sha256sum) || { echo "this self-test needs sha256sum." >&2; exit 1; }
command -v unzip >/dev/null 2>&1 || command -v tar >/dev/null 2>&1 || {
    echo "this self-test needs unzip or tar." >&2
    exit 1
}

root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' HUP INT TERM EXIT

work="$tmp/work"
fakebin="$tmp/bin"
payload="$tmp/payload"
mkdir -p "$work/.mvn/wrapper" "$fakebin"
cp "$root/mvnw" "$work/mvnw"

# CRLF is the byte pair a text-mode checksum reads differently on Windows. The file is not a zip;
# that is deliberate. Extraction failing is the observable proof that checksum validation passed.
printf 'maven-wrapper-checksum\015\012binary-payload\015\012' >"$payload"
sum=$(sha256sum -b "$payload")
sum=${sum%% *}
case $sum in
    0*) badsum=1${sum#?} ;;
    *)  badsum=0${sum#?} ;;
esac

cat >"$fakebin/wget" <<'EOS'
#!/bin/sh
out=
while [ "$#" -gt 0 ]; do
    if [ "$1" = -O ]; then
        shift
        out=$1
    fi
    shift
done
[ -n "$out" ] || exit 2
cp "$MVNW_TEST_PAYLOAD" "$out"
EOS
chmod +x "$fakebin/wget"

cat >"$fakebin/uname" <<'EOS'
#!/bin/sh
printf '%s
' 'MINGW64_NT-10.0'
EOS
chmod +x "$fakebin/uname"

cat >"$fakebin/cygpath" <<'EOS'
#!/bin/sh
last=
for arg in "$@"; do
    last=$arg
done
printf '%s
' "$last"
EOS
chmod +x "$fakebin/cygpath"

# A controlled stand-in for a Windows coreutils sha256sum. Its `-c` path honors the checksum
# format's text-mode marker by removing the carriage returns from this fixture's CRLF pairs; its
# `-b` path carries the leading backslash coreutils adds when a filename needs escaping. On Linux
# this is what makes the old checksum-file construction fail here in the same direction it failed
# on Depot Windows, instead of passing because Linux text and binary mode are the same.
cat >"$fakebin/sha256sum" <<EOS
#!/bin/sh
real='$real_sha256sum'
if [ "\${1:-}" = -b ]; then
    digest=\$("\$real" "\$@") || exit 1
    printf '%s%s\n' '\' "\$digest"
    exit 0
fi
if [ "\${1:-}" = -c ]; then
    IFS= read -r line || exit 1
    expected=\${line%% *}
    rest=\${line#* }
    file=\${rest#?}
    translated=
    case "\$rest" in
        " "*)
            translated=\$(mktemp) || exit 1
            tr -d '\015' <"\$file" >"\$translated" || { rm -f -- "\$translated"; exit 1; }
            file=\$translated
            ;;
    esac
    actual=\$("\$real" -b "\$file" 2>/dev/null) || actual=
    actual=\${actual%% *}
    [ -z "\$translated" ] || rm -f -- "\$translated"
    if [ "\$actual" = "\$expected" ]; then
        printf '%s: OK\n' "\$file"
        exit 0
    fi
    printf '%s: FAILED\n' "\$file"
    exit 1
fi
exec "\$real" "\$@"
EOS
chmod +x "$fakebin/sha256sum"

write_properties() {
    cat >"$work/.mvn/wrapper/maven-wrapper.properties" <<EOS
wrapperVersion=3.3.4
distributionType=only-script
distributionUrl=https://example.invalid/apache-maven-test-bin.zip
distributionSha256Sum=$1
EOS
}

run_wrapper() {
    set +e
    out=$(cd "$work" && PATH="$fakebin:$PATH" \
        MVNW_TEST_PAYLOAD="$payload" MAVEN_USER_HOME="$tmp/m2" \
        MVNW_USERNAME= MVNW_PASSWORD= MVNW_VERBOSE= \
        sh ./mvnw --version 2>&1)
    rc=$?
    set -e
    printf '%s' "$out"
    return "$rc"
}

write_properties "$(printf '%s' "$sum" | tr 'a-f' 'A-F')"
out=$(run_wrapper) || :
case $out in
    *Failed\ to\ validate\ Maven\ distribution\ SHA-256*)
        echo "correct binary digest was rejected." >&2
        exit 1
        ;;
    *failed\ to\ unzip*|*failed\ to\ untar*)
        ;;
    *)
        echo "correct digest did not reach extraction; output was:" >&2
        printf '%s\n' "$out" >&2
        exit 1
        ;;
esac

write_properties "$badsum"
out=$(run_wrapper) || :
case $out in
    *Failed\ to\ validate\ Maven\ distribution\ SHA-256*) ;;
    *)
        echo "wrong digest was not rejected; output was:" >&2
        printf '%s\n' "$out" >&2
        exit 1
        ;;
esac

echo 'self-test: ok'
