#!/usr/bin/env python3
"""Differential test: swm-uci's formatter against a real `uci` binary.

Each input goes through `uci import test` + `uci -N export test` in a scratch config dir, and through the
formatter; success/failure and the exported text must match.

  tests/fuzz_uci.py [-n N] [-s SEED] [FILE...]

Checks the cases from test_format.py, N random inputs (default 3000), and the given files
(e.g. /etc/config/* from a firmware image). Needs `uci` in PATH (e.g. nix shell nixpkgs#uci).
"""
import argparse, os, random, subprocess, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_format import CASES, fmt  # noqa: E402

CHARS = ['a', 'b', 'x', '_', '-', '1', '.', ':', ' ', "'", '"', '\\', '#', ';', '\t', 'é', '$', '\n', '\r']


def random_input(R):
    def word(names=True):
        base = R.choice(['a', 'b', 'lan', 'port1', 'x_y']) if names and R.random() < 0.7 else \
            ''.join(R.choice(CHARS) for _ in range(R.randint(0, 5)))
        style = R.random()
        if style < 0.4:
            return base.replace('\n', '').replace(' ', '')
        if style < 0.6:
            return "'" + base + "'"
        if style < 0.8:
            return '"' + base + '"'
        if style < 0.9:
            return base + '\\\n' + R.choice(['', ' ', 'z'])
        return "'" + base + "'" + R.choice(['x', '"y"', ''])

    def line():
        c = R.random()
        ws = R.choice(['', ' ', '\t', '  '])
        end = R.choice(['', '', ' # c', ';', '; option q r', "'; o q r", ' extra'])
        if c < 0.25:
            return ws + R.choice(['config', 'c']) + ' ' + R.choice(['iface', 'port', 'a-b', word(False)]) + \
                R.choice(['', ' ' + word(), ' ' + R.choice(['lan', 'wan', 'a'])]) + end
        if c < 0.55:
            return ws + R.choice(['option', 'o']) + ' ' + R.choice(['name', 'vlan', word()]) + \
                R.choice(['', ' ' + word(False), " ''", ' ' + word(False)]) + end
        if c < 0.75:
            return ws + R.choice(['list', 'l']) + ' ' + R.choice(['ports', 'name', word()]) + ' ' + word(False) + end
        if c < 0.82:
            return ws + R.choice(['package test', 'package other', 'p test', '# comment', '', 'bogus x'])
        return ws + R.choice(['config iface', 'option name v', "config port 'p1'", 'list ports a'])

    return '\n'.join(line() for _ in range(R.randint(1, 8))) + R.choice(['\n', '', '\r\n', '\n\n'])


def real(text):
    with tempfile.TemporaryDirectory() as tmp:
        conf, save = os.path.join(tmp, 'c'), os.path.join(tmp, 's')
        os.mkdir(conf)
        os.mkdir(save)
        base = ['uci', '-c', conf, '-t', save]
        r = subprocess.run(base + ['import', 'test'], input=text.encode('utf-8', 'surrogateescape'), capture_output=True)
        if r.returncode:
            return None
        r = subprocess.run(base + ['-N', 'export', 'test'], capture_output=True)
        if r.returncode:
            return None
        return r.stdout.decode('utf-8', 'surrogateescape').rstrip('\n') + '\n'


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('-n', type=int, default=3000)
    ap.add_argument('-s', '--seed', type=int, default=1)
    ap.add_argument('files', nargs='*')
    a = ap.parse_args()
    R = random.Random(a.seed)
    inputs = [('case: ' + d, t) for d, t, _ in CASES]
    inputs += [('random #%d' % i, random_input(R)) for i in range(a.n)]
    inputs += [('file: ' + f, open(f, encoding='utf-8', errors='surrogateescape').read()) for f in a.files]
    bad = 0
    for what, text in inputs:
        want, got = real(text), fmt(text)
        if got != want:
            bad += 1
            if bad <= 5:
                print('MISMATCH %s\ninput=%r\nuci=%r\nswm-uci=%r\n' % (what, text, want, got))
    print('%d inputs, %d mismatches' % (len(inputs), bad))
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main()
