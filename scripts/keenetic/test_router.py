#!/usr/bin/env python3
"""Offline stateful ndmc simulation. Never connects to a router or network."""
import os
import pathlib
import subprocess
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).with_name('qovu-router.sh')
MOCK = '''#!/usr/bin/python3
import os, pathlib, sys
root=pathlib.Path(os.environ['MOCK_ROOT'])
c=sys.argv[2]
with (root/'calls').open('a') as f: f.write(c+'\\n')
if os.environ.get('FAIL_ON') == c:
    print('Command::Base error[7405602]: argument parse error.')
    sys.exit(0) # Deliberately emulate ndmc device errors with successful exit.
if c == 'show running-config':
    print('password NEVER_PRINT_SECRET')
    print('opkg dns-override')
    if (root/'group').exists(): print('object-group fqdn QOVU_AUTO')
elif c == 'object-group fqdn QOVU_AUTO':
    (root/'group').touch(); print('group created')
elif c == 'no object-group fqdn QOVU_AUTO':
    (root/'group').unlink(missing_ok=True); print('group removed')
elif c.startswith('show object-group'):
    print('enabled: yes\\nfqdn-count: 1\\nipv4-addresses-count: 0')
elif c == 'show interface OpkgTun0': print('state: up')
else: print('accepted')
'''


class RouterTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.ndmc = self.bin / 'ndmc'
        self.ndmc.write_text(MOCK)
        self.ndmc.chmod(0o755)
        # Avoid ten-second delays and make apply tests independent of runner UID.
        for name, body in [('sleep', 'exit 0'), ('id', 'echo 0')]:
            p = self.bin / name
            p.write_text('#!/bin/sh\n' + body + '\n')
            p.chmod(0o755)
        self.env = dict(os.environ, QOVU_NDMC=str(self.ndmc),
                        QOVU_STATE_DIR=str(self.root/'state'), MOCK_ROOT=str(self.root),
                        PATH=str(self.bin)+':'+os.environ['PATH'])
        self.proc = self.root/'proc'
        (self.proc/'net').mkdir(parents=True)
        self.env['QOVU_PROC_ROOT'] = str(self.proc)
        self.shell = os.environ.get('TEST_SHELL', '/bin/sh').split()

    def tearDown(self):
        self.tmp.cleanup()

    def run_script(self, *args):
        return subprocess.run(self.shell + [str(SCRIPT), *args], env=self.env,
                              text=True, capture_output=True, timeout=15)

    def calls(self):
        p = self.root/'calls'
        return p.read_text().splitlines() if p.exists() else []

    def test_apply_and_rollback(self):
        r = self.run_script('apply')
        self.assertEqual(r.returncode, 0, r.stdout+r.stderr)
        self.assertTrue((self.root/'state/applied').exists())
        calls = self.calls()
        self.assertIn('opkg object-group fqdn QOVU_AUTO enable', calls)
        self.assertLess(calls.index('object-group fqdn QOVU_AUTO'),
                        calls.index('object-group fqdn QOVU_AUTO include 2ip.io'))
        r = self.run_script('rollback')
        self.assertEqual(r.returncode, 0, r.stdout+r.stderr)
        self.assertFalse((self.root/'state').exists())
        self.assertFalse((self.root/'group').exists())
        self.assertFalse(any('configuration save' in c or 'QOVU_RAW' in c for c in self.calls()))
        self.assertFalse(any(c in ['opkg dns-override', 'no opkg dns-override'] for c in self.calls()))

    def test_zero_exit_device_error_triggers_rollback(self):
        self.env['FAIL_ON'] = 'opkg object-group fqdn QOVU_AUTO enable'
        r = self.run_script('apply')
        self.assertNotEqual(r.returncode, 0)
        self.assertFalse((self.root/'state').exists())
        self.assertIn('no dns-proxy route object-group QOVU_AUTO OpkgTun0 auto', self.calls())

    def test_existing_group_is_not_modified(self):
        (self.root/'group').touch()
        r = self.run_script('apply')
        self.assertNotEqual(r.returncode, 0)
        self.assertTrue((self.root/'group').exists())
        self.assertFalse(any(c.startswith('no ') for c in self.calls()))
        self.assertFalse((self.root/'state').exists())

    def test_reapply_refuses_without_mutation(self):
        self.assertEqual(self.run_script('apply').returncode, 0)
        before = self.calls()
        self.assertNotEqual(self.run_script('apply').returncode, 0)
        self.assertEqual(before, self.calls())

    def test_injection_rejected(self):
        for bad in ['[2ip.io](http://2ip.io)', 'x;reboot', 'a..com', '188.40.167.81', '-x.com', 'a.-b.com']:
            self.assertNotEqual(self.run_script('apply', bad).returncode, 0)
        self.assertEqual(self.calls(), [])

    def test_diagnose_no_writes_no_secret_config(self):
        r = self.run_script('diagnose')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn('NEVER_PRINT_SECRET', r.stdout+r.stderr)
        self.assertTrue(all(c.startswith('show ') for c in self.calls()))
        self.assertFalse((self.root/'state').exists())

    def test_dns_audit_maps_socket_without_arguments(self):
        (self.proc/'net/udp').write_text(
            'sl local_address rem_address st tx_queue rx_queue tr tm->when retrnsmt uid timeout inode\n'
            '0: 00000000:0035 00000000:0000 07 00000000:00000000 00:00000000 00000000 0 0 12345\n'
            '1: 00000000:0043 00000000:0000 07 00000000:00000000 00:00000000 00000000 0 0 12346\n')
        pid = self.proc/'2129'
        (pid/'fd').mkdir(parents=True)
        (pid/'fd/7').symlink_to('socket:[12345]')
        (pid/'fd/8').symlink_to('socket:[12346]')
        (pid/'exe').symlink_to('/opt/sbin/dnsmasq')
        (pid/'comm').write_text('dnsmasq\n')
        (pid/'cmdline').write_text('NEVER_READ_CMDLINE_SECRET')
        r = self.run_script('dns-audit')
        self.assertEqual(r.returncode, 0, r.stdout+r.stderr)
        self.assertIn('pid=2129 sockets=', r.stdout)
        self.assertIn('12345', r.stdout)
        self.assertIn('12346', r.stdout)
        self.assertIn('exe=/opt/sbin/dnsmasq', r.stdout)
        self.assertNotIn('NEVER_READ_CMDLINE_SECRET', r.stdout+r.stderr)
        self.assertNotIn('NEVER_PRINT_SECRET', r.stdout+r.stderr)
        self.assertTrue(all(c.startswith('show ') for c in self.calls()))
        self.assertFalse((self.root/'state').exists())

    def test_lock_is_respected(self):
        (self.root/'state.lock').mkdir()
        self.assertNotEqual(self.run_script('apply').returncode, 0)
        self.assertEqual(self.calls(), [])

    def test_incomplete_rollback_keeps_journal(self):
        self.assertEqual(self.run_script('apply').returncode, 0)
        self.env['FAIL_ON'] = 'no opkg object-group fqdn QOVU_AUTO enable'
        self.assertNotEqual(self.run_script('rollback').returncode, 0)
        self.assertTrue((self.root/'state/resolver').exists())
        self.assertTrue((self.root/'group').exists())
        del self.env['FAIL_ON']
        self.assertEqual(self.run_script('rollback').returncode, 0)
        self.assertFalse((self.root/'state').exists())


if __name__ == '__main__':
    unittest.main(verbosity=2)
