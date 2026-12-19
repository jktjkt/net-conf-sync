"""Unit tests for swm-uci's UCI formatter (the port of libuci's parser and printer).

Every case here is also checked against a real `uci` binary by tests/fuzz_uci.py.
Run: python3 -m unittest discover -s tests
"""
import importlib.machinery, importlib.util, os, unittest

_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'swm-uci')
_loader = importlib.machinery.SourceFileLoader('swm_uci', _path)
swm = importlib.util.module_from_spec(importlib.util.spec_from_loader('swm_uci', _loader))
_loader.exec_module(swm)

H = 'package test\n'
ERROR = None

# (description, input, expected `uci import test` + `uci -N export test` output, or ERROR)
CASES = [
    ('canonical text stays as is',
     "package test\n\nconfig iface 'lan'\n\toption proto 'static'\n\tlist dns '1.1.1.1'\n",
     H + "\nconfig iface 'lan'\n\toption proto 'static'\n\tlist dns '1.1.1.1'\n"),
    ('spaces, double quotes, unquoted values and comments are normalised',
     'config bridge-vlan\n    option vlan "300"   # comment\n    list ports port1:t\n',
     H + "\nconfig bridge-vlan\n\toption vlan '300'\n\tlist ports 'port1:t'\n"),
    ('anonymous sections stay anonymous',
     "config port\n\toption a 1\nconfig port\n\toption a 2\n",
     H + "\nconfig port\n\toption a '1'\n\nconfig port\n\toption a '2'\n"),
    ('; after an unquoted value drops the rest of the line',
     "config iface 'lan'\n\toption proto static; option mtu 1500\n",
     H + "\nconfig iface 'lan'\n\toption proto 'static'\n"),
    ('; after a quoted value separates commands',
     "config iface 'lan'\n\toption proto 'static'; option mtu 1500\n",
     H + "\nconfig iface 'lan'\n\toption proto 'static'\n\toption mtu '1500'\n"),
    ('; after a quoted value separates commands, without a space too',
     "config iface 'lan'\n\toption proto 'static';option mtu 1500\n",
     H + "\nconfig iface 'lan'\n\toption proto 'static'\n\toption mtu '1500'\n"),
    ('an empty value is ignored, it does not delete the option',
     "config iface 'lan'\n\toption a 1\n\toption a ''\n",
     H + "\nconfig iface 'lan'\n\toption a '1'\n"),
    ('a repeated named section is merged',
     "config iface 'lan'\n\toption a 1\nconfig iface 'lan'\n\toption b 2\n",
     H + "\nconfig iface 'lan'\n\toption a '1'\n\toption b '2'\n"),
    ('a repeated named section with another type is an error',
     "config iface 'lan'\nconfig port 'lan'\n",
     ERROR),
    ('option then list turns into a list',
     "config iface 'lan'\n\toption a 1\n\tlist a 2\n",
     H + "\nconfig iface 'lan'\n\tlist a '1'\n\tlist a '2'\n"),
    ('list then option replaces the list, keeping its position',
     "config iface 'lan'\n\tlist a 1\n\toption b x\n\toption a 2\n",
     H + "\nconfig iface 'lan'\n\toption a '2'\n\toption b 'x'\n"),
    ('a type containing # is cut when the saved file is parsed again, and the name is lost',
     "config 'if#x' 'lan'\n",
     H + "\nconfig if\n"),
    ('single quotes have no escapes',
     "config iface 'lan'\n\toption b 'it\\'s'\n",
     ERROR),
    ("' in a value is exported as '\\''",
     "config iface 'lan'\n\toption b \"it's\"\n",
     H + "\nconfig iface 'lan'\n\toption b 'it'\\''s'\n"),
    ('backslash escapes in double quotes',
     "config iface 'lan'\n\toption a \"x\\\"y\"\n",
     H + "\nconfig iface 'lan'\n\toption a 'x\"y'\n"),
    ('a trailing backslash continues the line',
     "config iface 'lan'\n\toption a abc\\\ndef\n",
     H + "\nconfig iface 'lan'\n\toption a 'abcdef'\n"),
    ('too many arguments',
     "config iface 'lan'\n\toption a 1 2\n",
     ERROR),
    ('invalid character in an option name',
     "config iface 'lan'\n\toption a-b 1\n",
     ERROR),
    ('option before the first section',
     "option a 1\n",
     ERROR),
    ('unterminated quote',
     "config iface 'lan'\n\toption a '1\n",
     ERROR),
    ('the package line is ignored by `uci import PKG`',
     "package other\nconfig iface 'lan'\n",
     H + "\nconfig iface 'lan'\n"),
    ('abbreviated commands',
     "c iface 'lan'\n\to a 1\n\tl b 2\n",
     H + "\nconfig iface 'lan'\n\toption a '1'\n\tlist b '2'\n"),
    ('CRLF line endings',
     "config iface 'lan'\r\n\toption a 1\r\n",
     H + "\nconfig iface 'lan'\n\toption a '1'\n"),
    ('a value spanning lines inside quotes',
     "config iface 'lan'\n\toption a 'x\ny'\n",
     H + "\nconfig iface 'lan'\n\toption a 'x\ny'\n"),
]


def fmt(text):
    try:
        return swm.norm(swm.uci_format('test', text))
    except swm.UciError:
        return ERROR


class Format(unittest.TestCase):
    def test_cases(self):
        for desc, text, want in CASES:
            with self.subTest(desc):
                self.assertEqual(fmt(text), want)

    def test_idempotent(self):
        for desc, text, want in CASES:
            if want is not ERROR:
                with self.subTest(desc):
                    self.assertEqual(fmt(want), want)


if __name__ == '__main__':
    unittest.main()
