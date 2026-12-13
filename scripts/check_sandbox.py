"""Check the source plists or each signed slice of the app and OCR worker."""
from pathlib import Path
import plistlib
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent


def check_entitlements(parent, worker, label):
    for key in ('com.apple.security.app-sandbox', 'com.apple.security.files.user-selected.read-write'):
        if parent.get(key) is not True:
            raise ValueError(f'Missing app entitlement {key} ({label})')
    if worker != {'com.apple.security.app-sandbox': True, 'com.apple.security.inherit': True}:
        raise ValueError(f'Unexpected OCR worker sandbox entitlements ({label})')


def architectures(path):
    return set(subprocess.check_output(['lipo', '-archs', path], text=True).split())


def signature(path, arch):
    output = subprocess.run(['codesign', '-dv', '--arch', arch, '--verbose=4', path],
                            capture_output=True, text=True, check=True).stderr
    return [line for line in output.splitlines() if line.startswith(('Authority=', 'TeamIdentifier=', 'Signature='))]


def entitlements(path, arch):
    return plistlib.loads(subprocess.check_output(
        ['codesign', '-d', '--arch', arch, '--entitlements', '-', '--xml', path], stderr=subprocess.DEVNULL))


def check_signed_app(app, worker):
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    slices = architectures(app / 'Contents/MacOS' / info['CFBundleExecutable'])
    if not slices or slices != architectures(worker):
        raise ValueError('OCR worker architecture mismatch')
    identity = signature(app, min(slices))
    for arch in sorted(slices):
        if signature(app, arch) != identity or signature(worker, arch) != identity:
            raise ValueError(f'Signing identity mismatch ({arch})')
        check_entitlements(entitlements(app, arch), entitlements(worker, arch), arch)


if __name__ == '__main__':
    try:
        if len(sys.argv) == 1:
            check_entitlements(
                plistlib.loads((ROOT / 'LibreShot/LibreShot/LibreShot.entitlements').read_bytes()),
                plistlib.loads((ROOT / 'OCRWorker/Worker.entitlements').read_bytes()), 'source')
        else:
            check_signed_app(*map(Path, sys.argv[1:]))
    except ValueError as error:
        raise SystemExit(str(error))
