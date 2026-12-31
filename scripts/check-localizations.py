#!/usr/bin/env python3
"""Offline localization gate for both products. Reads prepared files only."""
import json
import plistlib
import re
import subprocess
import sys
import unicodedata
from pathlib import Path

ROOT = Path(__file__).absolute().parent.parent
MATRIX = json.loads((ROOT / 'scripts/localization-matrix.json').read_text(encoding='utf-8'))
STORE = MATRIX['storeToApp']
LOCALES = set(STORE.values()) | set(MATRIX['additionalAppLocales'])
CATEGORIES = {lang: set(forms.split()) for forms, langs in MATRIX['pluralCategories'].items()
              for lang in langs.split()}
APP = ROOT / 'App/Resources'
SHARE = ROOT / 'ShareExtension/Resources'
PLURAL_KEYS = {'%lld points', '%lld pictures', 'Found %lld faces', '%lld years ago today',
               '%lld pictures could not be opened.'}
FILES = []


def require(condition, message):
    if not condition:
        raise ValueError(message)


def same(actual, expected, where):
    a, b = set(actual), set(expected)
    require(a == b, f'{where} missing {sorted(b-a)} unexpected {sorted(a-b)}')


def string_table(path):
    FILES.append(path)
    strings = {}
    for i, line in enumerate(path.read_text(encoding='utf-8').splitlines(), 1):
        pair = re.fullmatch(r'("(?:[^"\\]|\\.)*") = ("(?:[^"\\]|\\.)*");', line)
        require(pair, f'{path} line {i} uses an invalid string pair')
        key, text = map(json.loads, pair.groups())
        require(key not in strings and text.strip() and '\ufffd' not in text, f'{path} invalid {key}')
        require(text.count('\u2068') == text.count('\u2069'), f'{path} unbalanced bidi isolates {key}')
        strings[key] = text
    return strings


def formats(value):
    return sorted(re.findall(r'%(?:[1-9]\d*\$)?(?:@|lld|%)', value))


def validate_formats(strings, path):
    for key, value in strings.items():
        require(formats(value) == formats(key) and value.count('%') == len(formats(key)),
                f'{path} format mismatch for {key}')


def source_keys():
    swift = [*(ROOT / 'App').glob('*.swift'), *(ROOT / 'Packages').glob('*/Sources/**/*.swift')]
    ext = list((ROOT / 'ShareExtension').glob('*.swift'))

    def literals(files):
        return {key for path in files for key in re.findall(
            r'(?:String\(localized: |NSLocalizedString\()"([^"]+)"(?:,|\))', path.read_text(encoding='utf-8'))}

    content = ROOT / 'Packages/CirclesContent/Sources/CirclesContent'
    bank = (content / 'EmojiBank.swift').read_text(encoding='utf-8')
    names = bank + (content / 'Packs.swift').read_text(encoding='utf-8')
    categories = {'category.' + name for name in re.findall(r'\("([a-z]+)", "[^"]+\|', bank)}
    emojis = {'emoji.' + symbol for row in re.findall(r'"([^"\n]+\|[^"\n]+)"', names)
              for item in row.split('|') for symbol, sep, label in [item.partition(' ')]
              if sep and symbol and ord(symbol[0]) > 127}
    require(len(categories) == 7 and len(emojis) == 237, 'Check the emoji bank and its localization coverage')
    app_keys = literals(swift)
    same((k for k in app_keys if '%lld' in k), PLURAL_KEYS, 'Swift plural references')
    return (app_keys - PLURAL_KEYS) | emojis | categories, literals(ext), emojis


def plurals(path, locale):
    FILES.append(path)
    data = plistlib.loads(path.read_bytes())
    same(data, PLURAL_KEYS, path)
    forms = CATEGORIES[locale.split('-')[0]]
    for key, entry in data.items():
        rule = entry['count']
        require(entry['NSStringLocalizedFormatKey'] == '%#@count@'
                and rule['NSStringFormatSpecTypeKey'] == 'NSStringPluralRuleType'
                and rule['NSStringFormatValueTypeKey'] == 'lld', f'{path} invalid plural rule for {key}')
        same(rule, forms | {'NSStringFormatSpecTypeKey', 'NSStringFormatValueTypeKey'}, f'{path} {key}')
        for category in forms:
            text = rule[category]
            # In these categories the noun form or a spelled-out number can express the count.
            implicit = (locale == 'ar' and category in {'zero', 'one', 'two'}
                        or locale == 'he' and category in {'one', 'two'})
            require(text.strip() and ((implicit and '%' not in text)
                    or (text.count('%') == 1 and formats(text) == ['%lld'])),
                    f'{path} invalid count format in {key} {category}')


def resources():
    english_info = string_table(APP / 'en.lproj/InfoPlist.strings')
    app_keys, share_keys, emojis = source_keys()
    for root, keys, info in [
        (APP, app_keys, {'CFBundleDisplayName', 'Image', 'NSCameraUsageDescription',
                         'NSPhotoLibraryAddUsageDescription'}),
        (SHARE, share_keys, {'CFBundleDisplayName'})
    ]:
        same((folder.stem for folder in root.glob('*.lproj')), LOCALES, root)
        english = string_table(root / 'en.lproj/Localizable.strings')
        same(english, keys, root)
        for locale in sorted(LOCALES):
            folder = root / f'{locale}.lproj'
            table = string_table(folder / 'Localizable.strings')
            same(table, keys, folder)
            validate_formats(table, folder)
            purpose = string_table(folder / 'InfoPlist.strings')
            same(purpose, info, folder)
            if locale.split('-')[0] != 'en':
                require(table != english, f'{folder} untranslated table')
            if root == APP:
                plurals(folder / 'Localizable.stringsdict', locale)
                names = [unicodedata.normalize('NFC', table[k]).casefold() for k in emojis]
                require(len(names) == len(set(names)), f'{folder} ambiguous emoji answers')
                for key in ['NSCameraUsageDescription', 'NSPhotoLibraryAddUsageDescription']:
                    if locale.split('-')[0] != 'en':
                        require(purpose[key] != english_info[key], f'{folder} untranslated {key}')
    subprocess.run(['/usr/bin/plutil', '-lint', '-s', *sorted(set(FILES))], check=True)
    print(f'{len(LOCALES)} locales with {len(app_keys)} app strings, {len(PLURAL_KEYS)} plural rules, '
          f'{len(share_keys)} extension strings and both InfoPlist tables each')


def project():
    """Check target membership too. A complete folder can still be absent from a product."""
    path = ROOT / 'Circles.xcodeproj/project.pbxproj'
    project_data = json.loads(subprocess.check_output(['/usr/bin/plutil', '-convert', 'json', '-o', '-', path]))
    objects = project_data['objects']
    root = objects[project_data['rootObject']]
    same(root['knownRegions'], LOCALES | {'Base'}, 'Xcode regions')
    expected = {'Circles': {'InfoPlist.strings', 'Localizable.strings', 'Localizable.stringsdict'},
                'CirclesShare': {'InfoPlist.strings', 'Localizable.strings'},
                'CirclesUITests': {'Localizable.strings'}}
    targets = {objects[t]['name']: objects[t] for t in root['targets']}
    parents = {ref: group for group in objects.values() if group['isa'] == 'PBXGroup'
               for ref in group.get('children', [])}
    for name, tables in expected.items():
        files = [objects[f]['fileRef'] for p in targets[name]['buildPhases']
                 if objects[p]['isa'] == 'PBXResourcesBuildPhase' for f in objects[p]['files']]
        variants = [ref for ref in files if objects[ref]['isa'] == 'PBXVariantGroup']
        same((objects[ref]['name'] for ref in variants), tables, name)
        for ref in variants:
            group = objects[ref]
            same((objects[child]['path'] for child in group['children']),
                 (f'{locale}.lproj/{group["name"]}' for locale in LOCALES), name)
            location = 'ShareExtension' if name == 'CirclesShare' else 'App'
            require(parents[ref]['path'] == 'Resources' and
                    any(g.get('path') == location and any(objects[c] is parents[ref] for c in g.get('children', []))
                        for g in objects.values() if g['isa'] == 'PBXGroup'), f'{name} resource folder')
    print('App, extension and UI test target membership checked')


if __name__ == '__main__':
    try:
        require(len(LOCALES) == 57 and len(STORE) == 50, 'Unexpected locale matrix')
        resources()
        project()
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as error:
        sys.exit(f'error: {error}')
