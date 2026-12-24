#!/usr/bin/env sh
# Regression test for the wrapper's distribution checksum path (#291). Depot Windows has no unzip,
# so mvnw deliberately downloads the .tar.gz distribution instead of the .zip. Validation still
# used the .zip digest, and the wrapper correctly refused the byte-correct .tar.gz as a mismatch.
# This test serves different bytes under the two artifact names, so accepting each artifact only
# under its own digest is observable without the network.
set -eu

if [ "${1:-}" != "--self-test" ]; then
    echo "usage: tools/mvnw-checksum.sh --self-test" >&2
    exit 2
fi

command -v sha256sum >/dev/null 2>&1 || { echo "this self-test needs sha256sum." >&2; exit 1; }
command -v tar >/dev/null 2>&1 || { echo "this self-test needs tar." >&2; exit 1; }

root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' HUP INT TERM EXIT

work="$tmp/work"
fakebin="$tmp/bin"
nounzip="$tmp/no-unzip"
zip_payload="$tmp/zip-payload"
tar_payload="$tmp/tar-payload"
mkdir -p "$work/.mvn/wrapper" "$fakebin" "$nounzip"
cp "$root/mvnw" "$work/mvnw"

printf 'zip artifact bytes\015\012' >"$zip_payload"
printf 'different tar artifact bytes\015\012' >"$tar_payload"
zip_sum=$(sha256sum "$zip_payload")
zip_sum=${zip_sum%% *}
tar_sum=$(sha256sum "$tar_payload")
tar_sum=${tar_sum%% *}
case $zip_sum in
    0*) bad_zip_sum=1${zip_sum#?} ;;
    *)  bad_zip_sum=0${zip_sum#?} ;;
esac
case $tar_sum in
    0*) bad_tar_sum=1${tar_sum#?} ;;
    *)  bad_tar_sum=0${tar_sum#?} ;;
esac

cat >"$fakebin/wget" <<'EOS'
#!/bin/sh
out=
url=
while [ "$#" -gt 0 ]; do
    case $1 in
        -O)
            shift
            out=$1
            ;;
        -*) ;;
        *) url=$1 ;;
    esac
    shift
done
[ -n "$out" ] || exit 2
case $url in
    *.tar.gz) src=$MVNW_TEST_TAR_PAYLOAD ;;
    *) src=$MVNW_TEST_ZIP_PAYLOAD ;;
esac
cp "$src" "$out"
EOS
chmod +x "$fakebin/wget"

# The tar fallback is selected by the absence of unzip, so the inner run needs a PATH that really
# lacks it. Link only the commands mvnw and the fake downloader need; PATH itself is the fixture.
for tool in sh dirname basename tr uname mktemp mkdir rm cp sha256sum tar gzip mv ls cat; do
    source=$(command -v "$tool") || { echo "this self-test needs $tool." >&2; exit 1; }
    ln -s "$source" "$nounzip/$tool"
done

write_properties() {
    cat >"$work/.mvn/wrapper/maven-wrapper.properties" <<EOS
wrapperVersion=3.3.4
distributionType=only-script
distributionUrl=https://example.invalid/apache-maven-test-bin.zip
distributionSha256Sum=$1
distributionTarGzSha256Sum=$2
EOS
}

run_wrapper() {
    testpath=$1
    set +e
    out=$(cd "$work" && PATH="$testpath" \
        MVNW_TEST_ZIP_PAYLOAD="$zip_payload" MVNW_TEST_TAR_PAYLOAD="$tar_payload" \
        MAVEN_USER_HOME="$tmp/m2" MVNW_USERNAME= MVNW_PASSWORD= MVNW_VERBOSE= \
        sh ./mvnw --version 2>&1)
    rc=$?
    set -e
    printf '%s' "$out"
    return "$rc"
}

expect_validation_error() {
    case $1 in
        *Failed\ to\ validate\ Maven\ distribution\ SHA-256*) ;;
        *)
            echo "wrong digest was not rejected; output was:" >&2
            printf '%s\n' "$1" >&2
            exit 1
            ;;
    esac
}

write_properties "$zip_sum" "$tar_sum"
out=$(run_wrapper "$fakebin:$PATH") || :
case $out in
    *Failed\ to\ validate\ Maven\ distribution\ SHA-256*)
        echo "correct zip digest was rejected." >&2
        exit 1
        ;;
    *failed\ to\ unzip*) ;;
    *)
        echo "correct zip digest did not reach extraction; output was:" >&2
        printf '%s\n' "$out" >&2
        exit 1
        ;;
esac

out=$(run_wrapper "$fakebin:$nounzip") || :
case $out in
    *Failed\ to\ validate\ Maven\ distribution\ SHA-256*)
        echo "correct tar.gz digest was rejected." >&2
        exit 1
        ;;
    *failed\ to\ untar*) ;;
    *)
        echo "correct tar.gz digest did not reach extraction; output was:" >&2
        printf '%s\n' "$out" >&2
        exit 1
        ;;
esac

write_properties "$bad_zip_sum" "$tar_sum"
out=$(run_wrapper "$fakebin:$PATH") || :
expect_validation_error "$out"

write_properties "$zip_sum" "$bad_tar_sum"
out=$(run_wrapper "$fakebin:$nounzip") || :
expect_validation_error "$out"

echo 'self-test: ok'
