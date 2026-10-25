#!/usr/bin/env python3
"""Keep libc imports and qualified calls portable to the static Linux SDK."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parent.parent


def libc_issues(source):
    """Check the repository's simple libc branches, including trailing line comments.

    This lexical tripwire is not a Swift parser: compound availability expressions
    are conservatively rejected, and static SDK compilation remains authoritative.
    """
    stack = []
    issues = []
    for number, raw_line in enumerate(source.splitlines(), 1):
        line = raw_line.split('//', 1)[0].strip()
        if line.startswith('#if '):
            stack.append({'condition': line[4:], 'imports': set(), 'line': number})
        elif line.startswith('#elseif '):
            stack[-1]['condition'] = line[8:]
        elif line == '#else':
            stack[-1]['condition'] = ''
        elif line == '#endif':
            block = stack.pop()
            if {'Darwin', 'Glibc'} <= block['imports'] and 'Musl' not in block['imports']:
                issues.append((block['line'], 'Darwin/Glibc imports need a Musl branch'))
        elif match := re.fullmatch(r'import (Darwin|Glibc|Musl)', line):
            if stack:
                stack[-1]['imports'].add(match[1])
            if match[1] == 'Glibc' and not any(
                    block['condition'] == 'canImport(Glibc)' for block in stack):
                issues.append((number, 'import Glibc must be guarded by canImport(Glibc)'))
        elif re.search(r'\bGlibc\.', line) and not line.startswith('//'):
            if not any(block['condition'] == 'canImport(Glibc)' for block in stack):
                issues.append((number, 'Glibc calls must be guarded by canImport(Glibc)'))
    return issues


class LinuxLibcImportsTests(unittest.TestCase):
    def test_sources_support_static_linux_sdk(self):
        failures = []
        for path in sorted((ROOT / 'Sources').rglob('*.swift')):
            for number, reason in libc_issues(path.read_text()):
                failures.append(f'{path.relative_to(ROOT)}:{number}: {reason}')
        self.assertEqual(failures, [], '\n'.join(failures))

    def test_rejects_non_darwin_glibc_fallback(self):
        source = '#if canImport(Darwin)\nimport Darwin\n#else\nimport Glibc\n#endif\n'
        self.assertEqual(len(libc_issues(source)), 2)

    def test_accepts_both_portable_branch_orders(self):
        for modules in [('Darwin', 'Glibc', 'Musl'), ('Darwin', 'Musl', 'Glibc')]:
            source = '#if ' + '\n#elseif '.join(
                f'canImport({module})\nimport {module}' for module in modules) + '\n#endif\n'
            self.assertEqual(libc_issues(source), [])

    def test_accepts_glibc_specific_feature(self):
        self.assertEqual(libc_issues('#if canImport(Glibc)\nimport Glibc\n#endif\n'), [])

    def test_trailing_comments_do_not_hide_unguarded_imports(self):
        self.assertEqual(len(libc_issues('import Glibc // Linux libc\n')), 1)

    def test_trailing_comments_preserve_branch_guards(self):
        source = ('#if canImport(Darwin) // Apple libc\nimport Darwin // macOS\n'
                  '#elseif canImport(Glibc) // GNU libc\nimport Glibc // glibc SDK\n'
                  '#elseif canImport(Musl) // Static SDK\nimport Musl // musl SDK\n'
                  '#endif // Platform selection\n')
        self.assertEqual(libc_issues(source), [])

    def test_rejects_non_darwin_qualified_call(self):
        self.assertEqual(len(libc_issues('#if canImport(Darwin)\nDarwin.read()\n'
                                        '#else\nGlibc.read()\n#endif\n')), 1)


if __name__ == '__main__':
    unittest.main()
