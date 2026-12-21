#!/usr/bin/env python3
"""Package a verified unsigned iPhoneOS app. Requires a completed Release build."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import zipfile
import shutil
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('app', type=Path, help='Release-iphoneos/ScreenTranslate.app')
parser.add_argument('output', type=Path, help='Output .ipa file')
parser.add_argument('--sidestore', action='store_true', help='Prepare a SideStore build without the unsupported ExtensionKit provider')
parser.add_argument('--no-extensions', action='store_true', help='Also omit sharing for SideStore accounts without a spare App ID')
args = parser.parse_args()
if args.no_extensions and not args.sidestore:
    parser.error('--no-extensions requires --sidestore')
# Work on a temporary copy so packaging never changes the supplied build.
# Release builds can still contain linker debug-map paths unless explicitly stripped.
staging = tempfile.TemporaryDirectory(prefix="screenreader-package-")
app = Path(staging.name) / args.app.name
shutil.copytree(args.app.resolve(), app, symlinks=True)
info = plistlib.loads((app / 'Info.plist').read_bytes())
assert info['DTPlatformName'] == 'iphoneos', 'A device build is required'
generator = (Path(__file__).resolve().parent / 'generate_project.py').read_text()
expected = re.search(r"'MARKETING_VERSION': '([^']+)', 'CURRENT_PROJECT_VERSION': '([^']+)'", generator)
assert expected, 'Version settings not found in generate_project.py'
assert info['CFBundleShortVersionString'] == expected.group(1), info['CFBundleShortVersionString']
assert info['CFBundleVersion'] == expected.group(2), info['CFBundleVersion']
assert info['CFBundleDisplayName'] == '读屏'
assert info['CFBundleName'] == 'Screenreader'
assert info.get('NSCameraUsageDescription'), 'Camera privacy description is required'
extensions = {'TranslateProvider': 'Extensions', 'TranslateShare': 'PlugIns'}
if args.sidestore:
    # SideStore changes the parent ID but leaves ExtensionKit IDs under
    # Extensions/ unchanged. iOS then rejects the entire update (IXError 8).
    # Restrict this change to the temporary copy, before any signing.
    omitted = ['TranslateProvider']
    if args.no_extensions:
        omitted.append('TranslateShare')
    for name in omitted:
        directory = app / extensions.pop(name)
        bundle = directory / (name + '.appex')
        if bundle.exists():
            shutil.rmtree(bundle)
        if directory.exists():
            directory.rmdir()  # Unexpected additional contents must fail the build.
    info.pop('com.apple.developer.translation-ui-provider.network-access', None)
    (app / 'Info.plist').write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
expected_bundles = {app / folder / (name + '.appex') for name, folder in extensions.items()}
assert set(app.rglob('*.appex')) == expected_bundles, 'Unexpected embedded app extensions'
localized_names = {}
for locale, expected in [('en', 'Screenreader'), ('zh-Hans', '读屏')]:
    strings = app / (locale + '.lproj') / 'InfoPlist.strings'
    localized = json.loads(subprocess.check_output(['/usr/bin/plutil', '-convert', 'json', '-o', '-', str(strings)], text=True))
    assert localized['CFBundleDisplayName'] == expected
    localized_names[locale] = expected
assert (app / '读屏全文.shortcut').exists()
assert (app / '屏译全文.shortcut').exists(), 'Keep the signed legacy workflow for existing users'
assert (app / '读屏快速.shortcut').exists() and (app / '读屏识图.shortcut').exists(), 'The 2.0 shortcuts must ship'
assert (app / '读屏.shortcut').exists(), 'The 2.2 shortcut that follows the chosen module must ship'
# The offline dictionaries. Their sources and licences are credited in 设置 › 词典.
dictionaries = {}
for name in ['en-zh.sqlite', 'ja-zh.sqlite']:
    path = app / name
    assert path.exists() and path.read_bytes()[:16] == b'SQLite format 3\x00', name
    dictionaries[name] = hashlib.sha256(path.read_bytes()).hexdigest()
assert info['UIDeviceFamily'] == [1], 'This deliverable targets iPhone only'
executable = app / info['CFBundleExecutable']
env = dict(os.environ)
architecture = subprocess.check_output(['xcrun', 'lipo', '-archs', str(executable)], env=env, text=True).strip()
assert architecture == 'arm64', architecture
unsigned_objects = [executable]
for p in app.rglob('*'):
    assert p.name not in {'_CodeSignature', 'embedded.mobileprovision'}, p
    assert not p.name.endswith('.xctest') and not p.name.startswith('XCTest'), p
    if p.is_file() and p != executable and p.read_bytes()[:4] in [b'\xcf\xfa\xed\xfe', b'\xfe\xed\xfa\xcf', b'\xca\xfe\xba\xbe']:
        unsigned_objects.append(p)
for binary in unsigned_objects:
    result = subprocess.run(['/usr/bin/codesign', '-dv', str(binary)], capture_output=True, text=True)
    assert result.returncode != 0 and 'not signed at all' in result.stderr, result.stderr
    subprocess.run(['xcrun', 'strip', '-S', str(binary)], env=env, check=True,
                   capture_output=True, text=True)
    # Do not publish local usernames or compilation directories via debug symbols.
    packed_binary = binary.read_bytes()
    assert b'/Users/' not in packed_binary and b'/home/' not in packed_binary, 'Local build path remains in binary'
    result = subprocess.run(['/usr/bin/codesign', '-dv', str(binary)], capture_output=True, text=True)
    assert result.returncode != 0 and 'not signed at all' in result.stderr, result.stderr
binary = executable.read_bytes()
assert '预览模型指令'.encode('utf-8') not in binary, 'Internal prompt preview must not be exposed'
for marker in [b'--fixture-', b'fixture.invalid', b'ui-test-key', b'--ui-test', b'--fixture-image', b'--fixture-vertical', b'--fixture-long', b'--fixture-askmode', b'--fixture-reader', b'--fixture-layout', b'--fixture-uncertain', b'--fixture-history', b'--fixture-popup', b'--fixture-language-card', b'--fixture-japanese', b'--fixture-furigana', b'--fixture-dark', b'--fixture-delayed', b'--fixture-retry-error', b'--fixture-review-table', b'--fixture-review-error', b'--fixture-detailed', b'--fixture-proofread', b'--fixture-chat', b'--fixture-defaults', b'--fixture-lines', b'--fixture-plain-reply', b'--fixture-image-overlay', b'--fixture-reader-collapsed', b'--fixture-error', b'--fixture-dictionary-home', b'--fixture-speedlog', b'--fixture-provisional', b'--fixture-dictionary-dot', b'--fixture-dictionary-fail', b'--fixture-module=', b'--fixture-scene', b'--fixture-overlay-metrics', b'--fixture-shorter=', b'--fixture-no-glass', b'--fixture-flip-angle=', b'--fixture-accent=', b'--screenreader-glass-card-tint=', b'ScreenTranslate.UITest', b'REVIEW_FAIL', b'DebugFixtures', b'SimulateActionButtonIntent', b'SimulatorActionButtonView', b'SimulatorScreenshot', b'demo-key', b'DATE_REVIEW']:
    assert marker not in binary, marker
metadata = json.loads((app / 'Metadata.appintents/extract.actionsdata').read_text())
assert set(metadata['actions']) == {'ScreenCardIntent', 'OpenCardDetailIntent', 'TextCardIntent', 'TranslateScreenshotIntent', 'TranslateTextIntent', 'TranslateScreenshotDocumentIntent',
                                    'RecognizeScreenshotTextIntent', 'QuickDocumentIntent', 'ImageScreenshotIntent',
                                    'CurrentModuleIntent', 'OpenReaderLanguageIntent', 'ReaderChoiceIntent', 'ReaderSnippetIntent',
                                    # 2.3: the result as a notification, and which way to show it.
                                    'TranslateScreenshotNotificationIntent', 'QuickNotificationIntent', 'ResultStyleIntent'}
assert len(metadata['autoShortcuts']) == 1
assert metadata['actions']['OpenReaderLanguageIntent']['isDiscoverable'] is True
for name in ['ReaderChoiceIntent', 'ReaderSnippetIntent']:
    assert metadata['actions'][name]['isDiscoverable'] is False
assert any('screenreader-translate' in url_type['CFBundleURLSchemes'] for url_type in info['CFBundleURLTypes'])
assert metadata['actions']['TranslateScreenshotIntent']['isDiscoverable'] is False
# The model-backed actions keep the mode parameter older shortcuts pass.
for name in ['TranslateScreenshotIntent', 'TranslateTextIntent', 'TranslateScreenshotDocumentIntent']:
    action = metadata['actions'][name]
    mode = next(p for p in action['parameters'] if p['name'] == 'mode')
    assert mode['valueType']['linkEnumeration']['wrapper']['identifier'] == 'ShortcutTranslationMode'
    assert {'string': {'wrapper': 'saved'}} in mode['typeSpecificMetadata']

assert all((app / (n + '.shortcut')).read_bytes().startswith(b'AEA1') for n in ('读屏弹窗','读屏文字'))
assert bool(info.get('com.apple.developer.translation-ui-provider.network-access')) == ('TranslateProvider' in extensions)
for name, folder in extensions.items():
    path = app / folder / (name + '.appex')
    ext = plistlib.loads((path / 'Info.plist').read_bytes())
    assert ext['CFBundleIdentifier'] == info['CFBundleIdentifier'] + '.' + name
    assert ext['CFBundleVersion'] == info['CFBundleVersion']
    assert ext['CFBundleShortVersionString'] == info['CFBundleShortVersionString']
    assert (path / name) in unsigned_objects
    assert subprocess.check_output(['xcrun','lipo','-archs',path / name],env=env,text=True).strip() == 'arm64'
    if name == 'TranslateProvider':
        assert ext['EXAppExtensionAttributes']['EXExtensionPointIdentifier'] == 'com.apple.public.translation-ui-provider'
    else:
        assert ext['NSExtension']['NSExtensionPointIdentifier'] == 'com.apple.share-services'
    if args.sidestore:
        subprocess.run(['codesign','--force','--sign','-','--timestamp=none',path],check=True)
        subprocess.run(['codesign','--verify','--strict',path],check=True)
if args.sidestore:
    subprocess.run(['codesign','--force','--sign','-','--timestamp=none',app],check=True)
    subprocess.run(['codesign','--verify','--deep','--strict',app],check=True)
    signed = subprocess.check_output(['codesign','-d','--entitlements','-','--xml',app])
    assert not signed.strip() or 'com.apple.developer.translation-app' not in plistlib.loads(signed)
args.output.parent.mkdir(parents=True, exist_ok=True)
with zipfile.ZipFile(args.output, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as package:
    for p in sorted(app.rglob('*')):
        if p.is_file():
            assert not p.is_symlink(), 'Unexpected symbolic link in app bundle'
            package.write(p, str(Path('Payload') / app.name / p.relative_to(app)))
with zipfile.ZipFile(args.output) as package:
    assert package.testzip() is None
    names = package.namelist()
    assert all(name.startswith('Payload/ScreenTranslate.app/') for name in names)
    assert 'Payload/ScreenTranslate.app/Info.plist' in names
    assert 'Payload/ScreenTranslate.app/' + executable.name in names
    packed_info = plistlib.loads(package.read('Payload/ScreenTranslate.app/Info.plist'))
    assert packed_info == info
    if args.sidestore:
        assert not any(n.startswith('Payload/ScreenTranslate.app/Extensions/') for n in names)
        assert 'com.apple.developer.translation-ui-provider.network-access' not in packed_info
        for name in names:
            if '.appex/' in name:
                assert not args.no_extensions and name.startswith('Payload/ScreenTranslate.app/PlugIns/TranslateShare.appex/')

report = {
    'file': args.output.name,
    'version': info['CFBundleShortVersionString'],
    'build': info['CFBundleVersion'],
    'bundleIdentifier': info['CFBundleIdentifier'],
    'bundleName': info['CFBundleName'],
    'cameraUsageDescription': info['NSCameraUsageDescription'],
    'internalPromptPreview': 'Removed',
    'localizedDisplayNames': localized_names,
    'minimumOSVersion': info['MinimumOSVersion'],
    'platform': info['DTPlatformName'],
    'architecture': architecture,
    'extensions': list(extensions),
    'signature': 'Ad hoc without translation-app entitlement; requires SideStore re-signing' if args.sidestore else 'Unsigned: codesign confirms all bundled Mach-O objects are not signed',
    'embeddedProvisioningProfile': False,
    'debugAndSimulationCode': 'Excluded',
    'debugSymbolsAndLocalBuildPaths': 'Stripped and verified absent',
    'appIntents': sorted(metadata['actions']),
    'dictionaries': dictionaries,
    'zipCRC': 'Valid',
    'bytes': args.output.stat().st_size,
    'sha256': hashlib.sha256(args.output.read_bytes()).hexdigest(),
}
report_path = args.output.with_suffix('.verification.json')
report_path.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
staging.cleanup()
print(json.dumps(report, ensure_ascii=False, indent=2))
