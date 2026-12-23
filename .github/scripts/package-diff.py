#!/usr/bin/env python3
"""package-diff: compare two Android packages (two APKs or two AABs) by content.

Modes:

    <old> <new>         list every difference between the two packages that is not allowed:
                        entries in one package only; entries whose bytes differ; manifests and
                        resource tables that differ once decoded by aapt2 (`dump xmltree`,
                        `dump resources`); DEX files whose class or method lists differ.
                        Allowed: BUNDLE-METADATA/**, BundleConfig.pb, the JAR signature files
                        (META-INF/MANIFEST.MF, *.SF, *.RSA, *.DSA, *.EC), and DEX bytes whose
                        lists are equal.
    selftest <package>  plant changes in copies of a package and check that each is listed
                        or allowed as it should be, and that a truncated copy cannot be checked.

Needs ANDROID_HOME: aapt2 comes from its newest build-tools.

Exit: 0 no difference beyond the allowed ones, 1 a difference (each one listed) or a selftest
expectation was wrong, 2 cannot check (not a readable zip, no aapt2, aapt2 cannot decode an entry,
a DEX file it cannot read).
"""

import argparse
import collections
import difflib
import os
import re
import struct
import subprocess
import sys
import tempfile
import zipfile

ALLOWED = re.compile(r"BUNDLE-METADATA/.*|BundleConfig\.pb|META-INF/(MANIFEST\.MF|[^/]+\.(SF|RSA|DSA|EC))")
MANIFEST = re.compile(r"AndroidManifest\.xml|[^/]+/manifest/AndroidManifest\.xml")
TABLE = re.compile(r"resources\.arsc|[^/]+/resources\.pb")
DEX = re.compile(r"([^/]+/dex/)?classes\d*\.dex")

# One side of a comparison: the package's path, its entries by name, and a scratch dir for aapt2's inputs.
Side = collections.namedtuple("Side", "path entries work")


class CheckError(Exception):
    pass


# ---------------------------------------------------------------- reading packages

def read_package(path):
    try:
        with zipfile.ZipFile(path) as archive:
            return {info.filename: archive.read(info) for info in archive.infolist() if not info.is_dir()}
    except (OSError, zipfile.BadZipFile, zipfile.LargeZipFile) as e:
        raise CheckError(f"cannot read {path}: {e}")


def write_package(path, entries):
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, data in entries.items():
            archive.writestr(name, data)


def find_aapt2():
    build_tools = os.path.join(os.environ.get("ANDROID_HOME", ""), "build-tools")
    try:
        versions = sorted(os.listdir(build_tools), key=lambda v: [int(n) for n in re.findall(r"\d+", v)])
    except OSError:
        raise CheckError("no Android SDK build-tools: set ANDROID_HOME")
    for version in reversed(versions):
        aapt2 = os.path.join(build_tools, version, "aapt2")
        if os.access(aapt2, os.X_OK):
            return aapt2
    raise CheckError(f"no aapt2 under {build_tools}")


# ---------------------------------------------------------------- decoded manifests and resource tables

def side(path, work):
    os.makedirs(work)
    return Side(path, read_package(path), work)


def module_apk(package, name):
    """aapt2 reads an APK: an AAB module's manifest and resources.pb are put at the root of a new one."""
    if "/" not in name:
        return package.path
    module = name.split("/")[0]
    path = os.path.join(package.work, module + ".apk")
    if not os.path.exists(path):
        rooted = {"AndroidManifest.xml": f"{module}/manifest/AndroidManifest.xml", "resources.pb": f"{module}/resources.pb"}
        write_package(path, {root: package.entries[src] for root, src in rooted.items() if src in package.entries})
    return path


def decode(aapt2, package, name):
    apk = module_apk(package, name)
    args = ["dump", "xmltree", "--file", "AndroidManifest.xml"] if MANIFEST.fullmatch(name) else ["dump", "resources"]
    done = subprocess.run([aapt2, *args, apk], capture_output=True, text=True)
    if done.returncode != 0:
        raise CheckError(f"aapt2 cannot decode {name}: {done.stderr.strip()}")
    return done.stdout.splitlines()


# ---------------------------------------------------------------- DEX class and method lists

def uleb128(data, offset):
    value = shift = 0
    while True:
        byte = data[offset]
        offset += 1
        value |= (byte & 0x7F) << shift
        shift += 7
        if byte < 0x80:
            return value, offset


def dex_lists(data):
    """The classes a DEX file defines and their methods, as `Lpkg/Class;` and `Lpkg/Class;->name(params)return`."""
    if data[:4] != b"dex\n" or len(data) < 0x70:
        raise ValueError("no DEX header")
    (string_count, string_off, type_count, type_off, proto_count, proto_off, _field_count, _field_off,
     method_count, method_off, class_count, class_off) = struct.unpack_from("<12I", data, 0x38)

    def string(index):
        _length, start = uleb128(data, struct.unpack_from("<I", data, string_off + 4 * index)[0])
        return data[start:data.index(b"\0", start)].decode("utf-8", "backslashreplace")

    def type_name(index):
        return string(struct.unpack_from("<I", data, type_off + 4 * index)[0])

    def proto(index):
        _shorty, return_type, params_off = struct.unpack_from("<3I", data, proto_off + 12 * index)
        params = []
        if params_off:
            size = struct.unpack_from("<I", data, params_off)[0]
            params = [type_name(i) for i in struct.unpack_from(f"<{size}H", data, params_off + 4)]
        return f"({''.join(params)}){type_name(return_type)}"

    def method(index):
        class_index, proto_index, name_index = struct.unpack_from("<HHI", data, method_off + 8 * index)
        return f"{type_name(class_index)}->{string(name_index)}{proto(proto_index)}"

    lines = set()
    for index in range(class_count):
        class_index, _flags, _super, _interfaces, _source, _annotations, data_off, _values = \
            struct.unpack_from("<8I", data, class_off + 32 * index)
        lines.add(f"class {type_name(class_index)}")
        if data_off:
            lines.update(f"method {method(m)}" for m in class_methods(data, data_off))
    return sorted(lines)


def class_methods(data, offset):
    """The method indexes of one class_data_item: its direct, then its virtual methods."""
    sizes = []
    for _ in range(4):
        size, offset = uleb128(data, offset)
        sizes.append(size)
    static_fields, instance_fields, direct_methods, virtual_methods = sizes
    for _ in range(2 * (static_fields + instance_fields)):
        _value, offset = uleb128(data, offset)
    indexes = []
    for count in (direct_methods, virtual_methods):
        index = 0
        for _ in range(count):
            diff, offset = uleb128(data, offset)
            _flags, offset = uleb128(data, offset)
            _code, offset = uleb128(data, offset)
            index += diff
            indexes.append(index)
    return indexes


def read_dex_lists(data, name):
    try:
        return dex_lists(data)
    except (ValueError, IndexError, struct.error) as e:
        raise CheckError(f"cannot read the DEX file {name}: {e}")


# ---------------------------------------------------------------- comparing

def line_diff(name, old_lines, new_lines):
    changed = [line for line in difflib.unified_diff(old_lines, new_lines, n=0, lineterm="")
               if line[:1] in "+-" and not line.startswith(("+++", "---"))]
    return [f"{name}: {line[0]} {line[1:]}" for line in changed]


def entry_diff(aapt2, name, old, new):
    """The difference lines of one entry both packages have; none when it is allowed or equal."""
    old_data, new_data = old.entries[name], new.entries[name]
    if ALLOWED.fullmatch(name) or old_data == new_data:
        return []
    if MANIFEST.fullmatch(name) or TABLE.fullmatch(name):
        return line_diff(name, decode(aapt2, old, name), decode(aapt2, new, name))
    if DEX.fullmatch(name):
        return line_diff(name, read_dex_lists(old_data, name), read_dex_lists(new_data, name))
    return [f"bytes differ: {name}"]


def compare(old_path, new_path, aapt2):
    with tempfile.TemporaryDirectory(prefix="package-diff-") as work:
        old, new = side(old_path, os.path.join(work, "old")), side(new_path, os.path.join(work, "new"))
        old_names, new_names = old.entries.keys(), new.entries.keys()
        differences = [f"only in old: {n}" for n in sorted(old_names - new_names) if not ALLOWED.fullmatch(n)]
        differences += [f"only in new: {n}" for n in sorted(new_names - old_names) if not ALLOWED.fullmatch(n)]
        for name in sorted(old_names & new_names):
            differences += entry_diff(aapt2, name, old, new)
    return differences


def diff(old_path, new_path):
    differences = compare(old_path, new_path, find_aapt2())
    for line in differences:
        print(f"package-diff: {line}")
    print(f"package-diff: {len(differences)} difference(s) beyond the allowed ones")
    return 1 if differences else 0


# ---------------------------------------------------------------- selftest

def first(entries, pattern):
    name = next((n for n in sorted(entries) if re.fullmatch(pattern, n)), None)
    if name is None:
        raise CheckError(f"the package has no entry matching {pattern}")
    return name


def flip_last_byte(entries, pattern):
    name = first(entries, pattern)
    entries[name] = entries[name][:-1] + bytes([entries[name][-1] ^ 1])
    return name


def change_asset(entries):
    return flip_last_byte(entries, r"([^/]+/)?assets/.+")


def change_native_library(entries):
    return flip_last_byte(entries, r"([^/]+/)?lib/[^/]+/[^/]+\.so")


def add_entry(entries):
    entries["assets/package-diff-selftest"] = b"added"
    return "only in new: assets/package-diff-selftest"


def remove_entry(entries):
    name = first(entries, r"([^/]+/)?assets/.+")
    del entries[name]
    return f"only in old: {name}"


def change_allowed(entries):
    for name in [n for n in entries if ALLOWED.fullmatch(n)]:
        entries[name] += b"\n"
    entries["BUNDLE-METADATA/package-diff-selftest"] = b"added"


def change_dex_checksum(entries):
    name = first(entries, DEX.pattern)
    entries[name] = entries[name][:8] + bytes(b ^ 0xFF for b in entries[name][8:12]) + entries[name][12:]


def drop_dex_class(entries):
    """One class fewer in the header's count: the last class leaves the list, the file stays readable."""
    name = first(entries, DEX.pattern)
    data = bytearray(entries[name])
    struct.pack_into("<I", data, 0x60, struct.unpack_from("<I", data, 0x60)[0] - 1)
    entries[name] = bytes(data)
    return name


def rename_package_in(entries, pattern, package_name):
    """Change the app's package name inside one entry, keeping its length, so the entry still decodes."""
    name = first(entries, pattern)
    renamed = package_name[:-1] + ("q" if package_name[-1] != "q" else "z")
    data = entries[name]
    for encoding in ("utf-8", "utf-16-le"):
        data = data.replace(package_name.encode(encoding), renamed.encode(encoding))
    if data == entries[name]:
        raise CheckError(f"the package name {package_name} is not in {name}")
    entries[name] = data
    return name


def package_name(aapt2, package):
    manifest = first(package.entries, MANIFEST.pattern)
    match = re.search(r'package="([^"]+)"', "\n".join(decode(aapt2, package, manifest)))
    if not match:
        raise CheckError(f"no package name in {manifest}")
    return match.group(1)


def selftest_cases(name_of_package):
    """(title, plant, expectation): a plant returns the text one difference line must hold, or None for none."""
    return [
        ("a copy of itself passes", lambda e: None, None),
        ("a changed asset is listed", change_asset, "bytes differ"),
        ("a changed native library is listed", change_native_library, "bytes differ"),
        ("an added entry is listed", add_entry, "only in new"),
        ("a removed entry is listed", remove_entry, "only in old"),
        ("changed signature files and BUNDLE-METADATA pass", change_allowed, None),
        ("DEX bytes with equal lists pass", change_dex_checksum, None),
        ("a DEX with one class fewer is listed", drop_dex_class, "- class "),
        ("a changed manifest is listed",
         lambda e: rename_package_in(e, MANIFEST.pattern, name_of_package), "package="),
        ("a changed resource table is listed",
         lambda e: rename_package_in(e, TABLE.pattern, name_of_package), name_of_package),
    ]


def selftest_case(aapt2, path, plant, expectation, work):
    entries = read_package(path)
    named = plant(entries)
    planted = os.path.join(work, "planted" + os.path.splitext(path)[1])
    write_package(planted, entries)
    differences = compare(path, planted, aapt2)
    for line in differences[:5]:
        print(f"    {line}")
    if expectation is None:
        return not differences
    return any(expectation in line and (named or "") in line for line in differences)


def selftest_truncated(aapt2, path, work):
    truncated = os.path.join(work, "truncated" + os.path.splitext(path)[1])
    with open(path, "rb") as src, open(truncated, "wb") as dst:
        dst.write(src.read()[: os.path.getsize(path) // 2])
    try:
        compare(path, truncated, aapt2)
    except CheckError as e:
        print(f"    {e}")
        return True
    return False


def selftest(path):
    aapt2 = find_aapt2()
    results = []
    with tempfile.TemporaryDirectory(prefix="package-diff-selftest-") as work:
        cases = selftest_cases(package_name(aapt2, side(path, os.path.join(work, "package"))))
        for index, (title, plant, expectation) in enumerate(cases):
            print(f"package-diff selftest: {title}", flush=True)
            case_work = os.path.join(work, f"case-{index}")
            os.makedirs(case_work)
            results.append((title, selftest_case(aapt2, path, plant, expectation, case_work)))
        results.append(("a truncated package cannot be checked", selftest_truncated(aapt2, path, work)))
    failures = 0
    for title, ok in results:
        print(f"{'ok  ' if ok else 'FAIL'} {title}")
        failures += not ok
    print(f"package-diff selftest: {failures} failed")
    return 1 if failures else 0


def main(argv):
    parser = argparse.ArgumentParser(prog="package-diff", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("old", help="the old package, or `selftest`")
    parser.add_argument("new", help="the new package, or for selftest the package to plant changes in")
    args = parser.parse_args(argv)
    if args.old == "selftest":
        return selftest(os.path.abspath(args.new))
    return diff(os.path.abspath(args.old), os.path.abspath(args.new))


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except CheckError as e:
        print(f"package-diff: cannot check: {e}", file=sys.stderr)
        sys.exit(2)
    except Exception as e:
        print(f"package-diff: cannot check: unexpected {type(e).__name__}: {e}", file=sys.stderr)
        sys.exit(2)
