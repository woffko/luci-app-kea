'use strict';

import * as fs from 'fs';
import { test, equal, ok, tmpdir, rm_rf, mode, done } from './lib.uc';
import * as config from 'luci.kea.config';
import * as jsonc from 'luci.kea.jsonc';

// These tests replace the Kea binary with a validator that accepts any JSON
// object, so they run on any machine. test/ucode/target/config.uc repeats
// the important cases with the real binary.

const root = tmpdir();
let now = 1794415113;        // 2026-11-11 16:38:33 UTC

const ctx = config.context({
	root,
	run_dir: root + '/run',
	sbin_dir: root + '/sbin',
	clock: () => now,
	validator: (name, file) => {
		try {
			return type(json(fs.readfile(file))) == 'object' ?
				{ valid: true, output: 'accepted ' + name } :
				{ valid: false, output: 'not an object' };
		}
		catch (e) {
			return { valid: false, output: e.message };
		}
	}
});

const file = config.path(ctx, 'dhcp4');
const body = n => sprintf('{\n\t"Dhcp4": {\n\t\t"valid-lifetime": %d\n\t}\n}\n', n);

function backups() {
	return map(config.list_backups(ctx, 'dhcp4').items, item => item.id);
}

test('paths and names', () => {
	equal(file, root + '/etc/kea/kea-dhcp4.conf');
	equal(config.path(ctx, 'dhcp_ddns'), root + '/etc/kea/kea-dhcp-ddns.conf');
	equal(config.path(ctx, 'nope'), null);
	equal(config.binary(ctx, 'ctrl_agent'), root + '/sbin/kea-ctrl-agent');
});

test('read reports a missing file and an unknown name', () => {
	equal(config.read(ctx, 'nope'), { result: false, error: 'invalid config name' });
	equal(config.read(ctx, 'dhcp4'),
		{ result: false, error: 'config file does not exist', path: file });
});

test('the first save creates the file without a backup', () => {
	let saved = config.save(ctx, 'dhcp4', body(1));

	equal(saved, { result: true, path: file, backup: '', validation: 'accepted dhcp4', warnings: [],
		revision: config.revision(file) });
	equal(fs.readfile(file), body(1));
	equal(mode(file), '600');
	equal(backups(), []);
});

test('read returns the content byte for byte', () => {
	let read = config.read(ctx, 'dhcp4');

	equal(read.result, true);
	equal(read.content, body(1));
	equal(read.valid, true);
	equal(read.path, file);
});

test('a save backs up the previous file', () => {
	let saved = config.save(ctx, 'dhcp4', body(2));

	equal(saved.backup, '20261111T163833Z');
	equal(fs.readfile(file), body(2));
	equal(fs.readfile(ctx.backup_dir + '/kea-dhcp4.20261111T163833Z.conf'), body(1));
	equal(mode(ctx.backup_dir), '700');
	equal(mode(ctx.backup_dir + '/kea-dhcp4.20261111T163833Z.conf'), '600');
});

test('content the validator rejects changes nothing', () => {
	let saved = config.save(ctx, 'dhcp4', '{ broken');

	equal(saved.result, false);
	equal(saved.error, 'validation failed');
	ok(saved.validation, 'the validator output is returned');
	equal(fs.readfile(file), body(2));
	equal(backups(), [ '20261111T163833Z' ]);
	equal(fs.lsdir(ctx.conf_dir), [ 'backups', 'kea-dhcp4.conf' ]);
});

test('check validates content without touching the file or making a backup', () => {
	equal(config.check(ctx, 'dhcp4', body(9)), { valid: true, output: 'accepted dhcp4' });
	equal(config.check(ctx, 'dhcp4', '{ broken').valid, false);
	equal(config.check(ctx, 'nope', body(9)).valid, false);
	equal(config.check(ctx, 'dhcp4', null).valid, false);
	equal(fs.readfile(file), body(2));
	equal(backups(), [ '20261111T163833Z' ]);
	equal(fs.lsdir(ctx.conf_dir), [ 'backups', 'kea-dhcp4.conf' ]);
});

test('save refuses unknown names and non-string content', () => {
	equal(config.save(ctx, '../x', body(1)), { result: false, error: 'invalid config name' });
	equal(config.save(ctx, 'dhcp4', null), { result: false, error: 'invalid config content' });
	equal(config.save(ctx, 'dhcp4', { a: 1 }), { result: false, error: 'invalid config content' });
});

test('backups made in the same second get a sequence number', () => {
	config.save(ctx, 'dhcp4', body(3));
	config.save(ctx, 'dhcp4', body(4));

	equal(backups(), [ '20261111T163833Z_3', '20261111T163833Z_2', '20261111T163833Z' ]);
	equal(fs.readfile(ctx.backup_dir + '/kea-dhcp4.20261111T163833Z_3.conf'), body(3));
});

test('list_backups reports sizes and refuses unknown names', () => {
	let listed = config.list_backups(ctx, 'dhcp4');

	equal(listed.result, true);
	equal(listed.items[0], { id: '20261111T163833Z_3', size: length(body(3)) });
	equal(config.list_backups(ctx, 'nope'), { result: false, error: 'invalid config name' });
});

test('backup ids are validated strictly', () => {
	for (let id in [ '20261111T163833Z', '20261111T163833Z_12' ])
		equal(config.valid_backup_id(id), true, id);

	for (let id in [ '', '../../etc/passwd', '20261111T163833Z/..', '20261111T163833', 'x', null, 5,
	                 '20261111T163833Z_', '20261111T163833Z_x', ' 20261111T163833Z' ])
		equal(config.valid_backup_id(id), false, `${id}`);
});

test('restore puts a backup back and backs up the replaced file', () => {
	now += 60;

	let restored = config.restore(ctx, 'dhcp4', '20261111T163833Z');

	equal(restored, { result: true, path: file, restored: '20261111T163833Z', backup: '20261111T163933Z', warnings: [] });
	equal(fs.readfile(file), body(1));
	equal(fs.readfile(ctx.backup_dir + '/kea-dhcp4.20261111T163933Z.conf'), body(4));
});

test('restore refuses malformed, unknown and invalid backups', () => {
	equal(config.restore(ctx, 'nope', '20261111T163833Z').error, 'invalid config name');
	equal(config.restore(ctx, 'dhcp4', '../../etc/passwd').error, 'invalid backup id');
	equal(config.restore(ctx, 'dhcp4', '20991231T235959Z').error, 'backup does not exist');

	fs.writefile(ctx.backup_dir + '/kea-dhcp4.20000101T000000Z.conf', 'not json');

	let refused = config.restore(ctx, 'dhcp4', '20000101T000000Z');

	equal(refused.result, false);
	equal(refused.error, 'backup failed validation');
	equal(fs.readfile(file), body(1));

	fs.unlink(ctx.backup_dir + '/kea-dhcp4.20000101T000000Z.conf');
});

test('only the newest backups are kept, ordered across the _9/_10 boundary', () => {
	now += 60;

	for (let n = 100; n < 114; n++)
		equal(config.save(ctx, 'dhcp4', body(n)).result, true);

	let ids = backups();

	equal(length(ids), ctx.backup_keep);
	equal(ids[0], '20261111T164033Z_14');
	equal(ids[9], '20261111T164033Z_5');
	equal(fs.readfile(ctx.backup_dir + '/kea-dhcp4.' + ids[0] + '.conf'), body(112));
});

test('backups of one config do not touch those of another', () => {
	config.save(ctx, 'dhcp6', '{ "Dhcp6": {} }\n');
	config.save(ctx, 'dhcp6', '{ "Dhcp6": { "valid-lifetime": 1 } }\n');

	equal(length(config.list_backups(ctx, 'dhcp6').items), 1);
	equal(length(backups()), ctx.backup_keep);
});

test('list describes all four config files', () => {
	let items = config.list(ctx);

	equal(map(items, item => item.name), [ 'dhcp4', 'dhcp6', 'dhcp_ddns', 'ctrl_agent' ]);
	equal(items[0].exists, true);
	equal(items[0].size, length(body(113)));
	equal(items[2], {
		name: 'dhcp_ddns',
		title: 'DHCP DDNS',
		path: root + '/etc/kea/kea-dhcp-ddns.conf',
		exists: false,
		size: 0
	});
});

test('validate_all covers the control agent and reports missing parts', () => {
	fs.mkdir(root + '/sbin', 0o755);
	fs.writefile(root + '/sbin/kea-dhcp4', '#!/bin/sh\n');
	fs.chmod(root + '/sbin/kea-dhcp4', 0o755);

	let all = config.validate_all(ctx);

	equal(sort(keys(all)), [ 'ctrl_agent', 'dhcp4', 'dhcp6', 'dhcp_ddns' ]);
	equal(all.dhcp4, { config: file, installed: true, exists: true, valid: true, output: 'accepted dhcp4', warnings: [] });
	equal(all.ctrl_agent.installed, false);
	equal(all.ctrl_agent.valid, false);
	equal(all.ctrl_agent.output, 'binary or config file is missing');
});

// ---- the command line of the Kea binary ------------------------------------
//
// Stand-in binaries: shell scripts that tell how they were called.

const sbin = root + '/fake-sbin';
const real = config.context({ root, run_dir: root + '/run', sbin_dir: sbin });

function fake(name, script) {
	config.mkdir_p(sbin, 0o755);
	fs.writefile(sbin + '/' + name, '#!/bin/sh\n' + script + '\n');
	fs.chmod(sbin + '/' + name, 0o755);
}

test('the DHCP daemons are checked with their hooks loaded, the others are not', () => {
	fake('kea-dhcp4', 'echo "called with $1"');
	fake('kea-dhcp-ddns', 'echo "called with $1"');
	fs.writefile(config.path(real, 'dhcp_ddns'), '{}');

	equal(config.validate_file(real, 'dhcp4', file), { valid: true, output: 'called with -T' });
	equal(config.validate_file(real, 'dhcp_ddns', config.path(real, 'dhcp_ddns')),
		{ valid: true, output: 'called with -t' });
});

test('a Kea binary without the stricter check is asked the old way', () => {
	fake('kea-dhcp4', 'case "$1" in -t) echo checked;; *) echo "Usage: kea-dhcp4 [-v] [-t file]"; exit 1;; esac');

	equal(config.validate_file(real, 'dhcp4', file), { valid: true, output: 'checked' });
});

test('the reason a hook gives for a refusal is put first', () => {
	const log = [
		'2026-11-12 20:07:41.231 INFO  [kea-dhcp4.hooks/9166.1406] HOOKS_LIBRARY_LOADED hooks library loaded',
		'2026-11-12 20:07:41.231 ERROR [kea-dhcp4.ha-hooks/9166.1406] HA_CONFIGURATION_FAILED unsupported value for mode',
		'2026-11-12 20:07:41.232 ERROR [kea-dhcp4.dhcp4/9166.1406] DHCP4_PARSER_COMMIT_FAIL hook libraries failed to load',
		'2026-11-12 20:07:41.232 ERROR [kea-dhcp4.dhcp4/9166.1406] DHCP4_PARSER_COMMIT_FAIL hook libraries failed to load',
		'Error encountered: One or more hook libraries failed to load',
		'Usage: kea-dhcp4 -[v|V|W|X] [-d] [-{c|t|T} cfgfile]',
		'  -T file: check the configuration file doing hooks load and extra checks and exit'
	];

	equal(config.error_lines(join('\n', log)), [
		'HA_CONFIGURATION_FAILED unsupported value for mode',
		'DHCP4_PARSER_COMMIT_FAIL hook libraries failed to load'
	]);
	equal(config.error_lines('no log lines here'), []);
	equal(config.error_lines(null), []);

	fs.writefile(root + '/kea.log', join('\n', log) + '\n');
	fake('kea-dhcp4', 'cat ' + config.shellquote(root + '/kea.log') + '; exit 1');

	let check = config.validate_file(real, 'dhcp4', file);

	equal(check.valid, false);
	equal(split(check.output, '\n')[0], 'HA_CONFIGURATION_FAILED unsupported value for mode');
	equal(split(check.output, '\n')[2], '', 'a blank line separates the reasons from the full output');
	equal(split(check.output, '\n')[3], log[0]);
});

// ---- what the check of the Kea binary does not see -------------------------
//
// The cases are the ones measured with Kea 3.0.4: each of the refused names
// below passed "kea-dhcp4 -t" and "-T" and stopped the daemon at start.

const dhcp4 = members => sprintf('{ "Dhcp4": { %s } }', members);
const lease = name => dhcp4(sprintf('"lease-database": { "type": "memfile", "name": "%s" }', name));
const logger = output => dhcp4(sprintf(
	'"loggers": [ { "name": "kea-dhcp4", "output-options": [ { "output": "%s" } ] } ]', output));

test('a lease file outside the lease directory is reported', () => {
	for (let name in [ '/tmp/kea-leases4.csv', '/var/lib/kea/sub/x.csv', 'sub/x.csv', './x.csv',
	                   '/var/lib/kea//x.csv', '/var/lib/../lib/kea/x.csv', '/var/lib/kea/' ])
		equal(config.warnings(ctx, 'dhcp4', lease(name)),
			[ { code: 'lease-path', effect: 'no-start', value: name, directory: '/var/lib/kea' } ], name);

	equal(config.warnings(ctx, 'dhcp6',
		'{ "Dhcp6": { "lease-database": { "name": "/tmp/x6.csv" } } }'),
		[ { code: 'lease-path', effect: 'no-start', value: '/tmp/x6.csv', directory: '/var/lib/kea' } ],
		'memfile is the type when none is named');
});

test('a lease file Kea starts with is not reported', () => {
	for (let name in [ 'other4.csv', '/var/lib/kea/other4.csv' ])
		equal(config.warnings(ctx, 'dhcp4', lease(name)), [], name);

	equal(config.warnings(ctx, 'dhcp4', dhcp4('"lease-database": { "type": "memfile" }')), []);
	equal(config.warnings(ctx, 'dhcp4', dhcp4('"valid-lifetime": 600')), []);
	equal(config.warnings(ctx, 'dhcp4', dhcp4(
		'"lease-database": { "type": "memfile", "persist": false, "name": "/tmp/x.csv" }')), [],
		'the name is not used when the leases are not written');
});

test('a log file outside the log directory is reported with its logger', () => {
	for (let output in [ '/tmp/kea.log', '/var/log/kea/sub/x.log', 'sub/x.log', '/var/log/kea//x.log' ])
		equal(config.warnings(ctx, 'dhcp4', logger(output)),
			[ { code: 'log-path', effect: 'no-start', value: output, logger: 'kea-dhcp4', directory: '/var/log/kea' } ], output);

	for (let output in [ 'kea-dhcp4.log', '/var/log/kea/kea-dhcp4.log', 'syslog', 'syslog:kea4', 'stdout', 'stderr' ])
		equal(config.warnings(ctx, 'dhcp4', logger(output)), [], output);

	equal(length(config.warnings(ctx, 'dhcp4', dhcp4(
		'"loggers": [ { "name": "a", "output_options": [ { "output": "/tmp/a.log" }, { "output": "syslog" } ] },' +
		' { "name": "b", "output-options": [ { "output": "/tmp/b.log" } ] } ],' +
		' "lease-database": { "name": "/tmp/x.csv" }'))), 3,
		'both spellings of the option list, every logger, and the lease file');
});

test('only the DHCP daemons are checked, and only files that can be read', () => {
	// kea-dhcp-ddns and kea-ctrl-agent refuse such a log file in their check.
	equal(config.warnings(ctx, 'dhcp_ddns',
		'{ "DhcpDdns": { "loggers": [ { "name": "x", "output-options": [ { "output": "/tmp/x.log" } ] } ] } }'), []);
	equal(config.warnings(ctx, 'ctrl_agent',
		'{ "Control-agent": { "loggers": [ { "name": "x", "output-options": [ { "output": "/tmp/x.log" } ] } ] } }'), []);
	equal(config.warnings(ctx, 'dhcp4', 'not json'), []);
	equal(config.warnings(ctx, 'dhcp4', null), []);
	equal(config.warnings(ctx, 'dhcp4', '{ "Dhcp6": { "lease-database": { "name": "/tmp/x.csv" } } }'), []);
	equal(config.warnings(ctx, 'nope', lease('/tmp/x.csv')), []);
	equal(length(config.warnings(ctx, 'dhcp4',
		'// a comment\n{ "Dhcp4": { /* another */ "lease-database": { "name": "/tmp/x.csv" } } }\n')), 1,
		'comments do not hide the setting');
});

test('interfaces to listen on without retries for the sockets are reported', () => {
	const listen = members => dhcp4(sprintf('"interfaces-config": { %s }', members));
	const expected = value => [ { code: 'socket-retries', effect: 'no-listen', value } ];

	equal(config.warnings(ctx, 'dhcp4', listen('"interfaces": [ "br-lan" ]')), expected('br-lan'));
	equal(config.warnings(ctx, 'dhcp4', listen('"interfaces": [ "br-lan", "eth1/10.0.0.1" ]')),
		expected('br-lan, eth1/10.0.0.1'));
	equal(config.warnings(ctx, 'dhcp4', listen('"interfaces": [ "*" ]')), expected('*'));
	equal(config.warnings(ctx, 'dhcp4',
		listen('"interfaces": [ "br-lan" ], "service-sockets-max-retries": 0')), expected('br-lan'),
		'no retries is what Kea does without the parameter');
	equal(config.warnings(ctx, 'dhcp6',
		'{ "Dhcp6": { "interfaces-config": { "interfaces": [ "br-lan" ] } } }'), expected('br-lan'));

	equal(config.warnings(ctx, 'dhcp4',
		listen('"interfaces": [ "br-lan" ], "service-sockets-max-retries": 60')), []);
	equal(config.warnings(ctx, 'dhcp4', listen('"interfaces": [ ]')), [],
		'the file shipped with Kea listens on nothing');
	equal(config.warnings(ctx, 'dhcp4', dhcp4('"valid-lifetime": 600')), []);
	equal(config.warnings(ctx, 'dhcp_ddns',
		'{ "DhcpDdns": { "interfaces-config": { "interfaces": [ "br-lan" ] } } }'), []);
});

test('a peer URL without a port is reported: the pair cannot meet', () => {
	const pair = urls => dhcp4(sprintf(
		'"hooks-libraries": [ { "library": "/usr/lib/kea/hooks/libdhcp_lease_cmds.so" },' +
		' { "library": "/usr/lib/kea/hooks/libdhcp_ha.so", "parameters": { "high-availability": [ {' +
		' "this-server-name": "a", "mode": "hot-standby", "peers": [' +
		' { "name": "a", "url": "%s", "role": "primary" }, { "name": "b", "url": "%s", "role": "standby" } ] } ] } } ]',
		urls[0], urls[1]));
	const expected = (url, peer) => ({ code: 'ha-url-port', effect: 'no-pair', value: url, peer });

	equal(config.warnings(ctx, 'dhcp4', pair([ 'http://192.168.1.1/', 'http://192.168.1.2/' ])),
		[ expected('http://192.168.1.1/', 'a'), expected('http://192.168.1.2/', 'b') ]);
	equal(config.warnings(ctx, 'dhcp4', pair([ 'http://192.168.1.1:8001/', 'http://192.168.1.2' ])),
		[ expected('http://192.168.1.2', 'b') ]);
	equal(config.warnings(ctx, 'dhcp4', pair([ 'http://[fd00::1]/', 'http://192.168.1.2:0/' ])),
		[ expected('http://[fd00::1]/', 'a'), expected('http://192.168.1.2:0/', 'b') ]);

	equal(config.warnings(ctx, 'dhcp4', pair([ 'http://192.168.1.1:8001/', 'http://192.168.1.2:8001/' ])), []);
	equal(config.warnings(ctx, 'dhcp4', pair([ 'http://[fd00::1]:8002/', 'https://192.168.1.2:8443/kea' ])), []);
	equal(config.warnings(ctx, 'dhcp4', dhcp4(
		'"hooks-libraries": [ { "library": "/usr/lib/kea/hooks/libdhcp_other.so",' +
		' "parameters": { "high-availability": [ { "peers": [ { "name": "x", "url": "http://10.0.0.1/" } ] } ] } } ]')), [],
		'only the high availability hook is looked at');
});

test('the control socket of a daemon is found in its configuration', () => {
	const socket = members => dhcp4(members);

	equal(config.control_socket(ctx, 'dhcp4',
		socket('"control-socket": { "socket-type": "unix", "socket-name": "kea4-ctrl-socket" }')),
		root + '/run/kea4-ctrl-socket', 'a name without a directory is in the runtime directory');
	equal(config.control_socket(ctx, 'dhcp4',
		socket('"control-socket": { "socket-type": "unix", "socket-name": "/var/run/kea/x" }')),
		'/var/run/kea/x');
	equal(config.control_socket(ctx, 'dhcp4', socket(
		'"control-sockets": [ { "socket-type": "http", "socket-address": "127.0.0.1" },' +
		' { "socket-type": "unix", "socket-name": "second" } ]')),
		root + '/run/second', 'the list form, and only a socket of the kind that can be opened here');
	equal(config.control_socket(ctx, 'dhcp_ddns',
		'{ "DhcpDdns": { "control-socket": { "socket-name": "kea-ddns-ctrl-socket" } } }'),
		root + '/run/kea-ddns-ctrl-socket');
	equal(config.control_socket(ctx, 'dhcp4', socket('"valid-lifetime": 600')), null);
	equal(config.control_socket(ctx, 'dhcp4', socket('"control-socket": { "socket-type": "unix" }')), null);
	equal(config.control_socket(ctx, 'dhcp4', 'not json'), null);
});

test('save, read and validate_all pass the warnings on; nothing is refused for them', () => {
	let before = fs.readfile(file);
	let saved = config.save(ctx, 'dhcp4', lease('/tmp/x.csv'));
	let expected = [ { code: 'lease-path', effect: 'no-start', value: '/tmp/x.csv', directory: '/var/lib/kea' } ];

	equal(saved.result, true);
	equal(saved.warnings, expected);
	equal(fs.readfile(file), lease('/tmp/x.csv'));
	equal(config.read(ctx, 'dhcp4').warnings, expected);
	equal(config.validate_all(ctx).dhcp4.warnings, expected);
	equal(config.save(ctx, 'dhcp4', before).warnings, []);
});

test('where the loggers write', () => {
	equal(config.log_outputs(ctx, 'dhcp4', dhcp4('"valid-lifetime": 600')),
		[ { output: 'stdout', kind: 'console' } ], 'without loggers Kea prints');
	equal(config.log_outputs(ctx, 'dhcp4', logger('syslog')), [ { output: 'syslog', kind: 'syslog' } ]);
	equal(config.log_outputs(ctx, 'dhcp4', logger('syslog:kea4')), [ { output: 'syslog:kea4', kind: 'syslog' } ]);
	equal(config.log_outputs(ctx, 'dhcp4', logger('stderr')), [ { output: 'stderr', kind: 'console' } ]);
	equal(config.log_outputs(ctx, 'dhcp4', 'not json'), []);

	// As in the files shipped with Kea: a name without a directory, and
	// OpenWrt has no /var/log/kea.
	equal(config.log_outputs(ctx, 'dhcp4', logger('kea-dhcp4.log')),
		[ { output: 'kea-dhcp4.log', kind: 'file', path: '/var/log/kea/kea-dhcp4.log', lost: true } ]);
	equal(config.log_outputs(ctx, 'dhcp_ddns',
		'{ "DhcpDdns": { "loggers": [ { "name": "x", "output-options": [ { "output": "kea-ddns.log" } ] } ] } }'),
		[ { output: 'kea-ddns.log', kind: 'file', path: '/var/log/kea/kea-ddns.log', lost: true } ]);

	config.mkdir_p(root + '/var/log/kea', 0o755);

	equal(config.log_outputs(ctx, 'dhcp4', logger('kea-dhcp4.log'))[0].lost, false);
	equal(config.log_outputs(ctx, 'dhcp4', logger('/var/log/kea/x.log')),
		[ { output: '/var/log/kea/x.log', kind: 'file', path: '/var/log/kea/x.log', lost: false } ]);
	equal(config.log_outputs(ctx, 'dhcp4', logger('/tmp/x.log')),
		[ { output: '/tmp/x.log', kind: 'file', path: '/tmp/x.log', lost: false } ],
		'a file elsewhere is a matter for start_warnings');
	equal(map(config.log_outputs(ctx, 'dhcp4', dhcp4(
		'"loggers": [ { "name": "a", "output-options": [ { "output": "syslog" }, { "output": "a.log" } ] },' +
		' { "name": "b", "output-options": [ { "output": "syslog" } ] } ]')), item => item.output),
		[ 'syslog', 'a.log' ], 'each output once');
});

/* ---- a subnet on an interface Kea does not listen on ---------------------- */

test('a subnet bound to an interface that interfaces-config does not list is warned about', () => {
	const conf = (interfaces, extra) => sprintf('{ "Dhcp4": { "interfaces-config": { "interfaces": %J, "service-sockets-max-retries": 60 }, ' +
		'"subnet4": [ { "id": 1, "subnet": "10.0.87.0/24", "interface": "bond0.87" }, { "id": 2, "subnet": "10.9.0.0/24" } ]%s } }',
		interfaces, extra ?? '');
	const warned = (interfaces, extra) => filter(config.warnings(ctx, 'dhcp4', conf(interfaces, extra)), w => w.code == 'subnet-interface');

	// As on a router of the owner: a subnet on bond0.87, and an empty list.
	equal(warned([]), [ { code: 'subnet-interface', effect: 'no-listen', value: '10.0.87.0/24', interface: 'bond0.87' } ]);
	equal(warned([ 'br-lan' ]), [ { code: 'subnet-interface', effect: 'no-listen', value: '10.0.87.0/24', interface: 'bond0.87' } ]);
	equal(warned([ 'bond0.87' ]), []);
	equal(warned([ 'bond0.87/10.0.87.1' ]), [], 'a device with an address');
	equal(warned([ '*' ]), [], 'every interface');
	equal(warned([ 'bond0.87' ], ', "shared-networks": [ { "name": "x", "interface": "eth5", "subnet4": [ { "id": 3, "subnet": "10.5.0.0/24" } ] } ]'),
		[ { code: 'subnet-interface', effect: 'no-listen', value: '10.5.0.0/24', interface: 'eth5' } ], 'the interface of a shared network');
});

/* ---- secrets, includes and scripts ---------------------------------------- */

const DDNS = '{\n' +
	'\t// the key the DNS server knows\n' +
	'\t"DhcpDdns": {\n' +
	'\t\t"tsig-keys": [ { "name": "k", "algorithm": "HMAC-SHA256", "secret": "c2VjcmV0" } ],\n' +
	'\t\t"hooks-libraries": [ { "library": "x", "parameters": { "basic-auth-password" : "p\\"w", "password-file": "/etc/kea/pw" } } ],\n' +
	'\t\t"user-context": { "password-hint": "none", "secretary": "x" }\n' +
	'\t}\n' +
	'}\n';

test('a reader gets the passwords and secrets of a file masked, and nothing else changed', () => {
	let masked = config.mask_secrets(DDNS);

	equal(masked.masked, 2);
	ok(index(masked.content, '"secret": "' + config.MASK + '"') > 0, 'the TSIG secret');
	ok(index(masked.content, '"basic-auth-password" : "' + config.MASK + '"') > 0, 'with the space before the colon kept');
	ok(index(masked.content, '"password-file": "/etc/kea/pw"') > 0, 'a path to a secret stays');
	ok(index(masked.content, '"password-hint": "none"') > 0 && index(masked.content, '"secretary": "x"') > 0,
		'other names that only contain the word stay');
	ok(index(masked.content, '// the key the DNS server knows') > 0, 'comments stay');
	equal(index(masked.content, 'c2VjcmV0'), -1);

	fs.writefile(config.path(ctx, 'dhcp_ddns'), DDNS);

	let reply = config.read_masked(ctx, 'dhcp_ddns');

	equal(reply.masked, 2);
	equal(index(reply.content, 'c2VjcmV0'), -1);
	equal(config.read(ctx, 'dhcp_ddns').content, DDNS, 'a writer reads the file as it is');
	fs.unlink(config.path(ctx, 'dhcp_ddns'));
});

test('a text with a masked secret is not written back', () => {
	let before = fs.readfile(file);
	let masked = config.mask_secrets(DDNS).content;

	equal(config.forbidden(ctx, 'dhcp_ddns', masked),
		'a secret in this text is masked; open the page with write access to change the file');
	equal(config.forbidden(ctx, 'dhcp_ddns', DDNS), null);
	equal(config.save(ctx, 'dhcp4', '{ "Dhcp4": { "user-context": { "password": "' + config.MASK + '" } } }').error,
		'refused: a secret in this text is masked; open the page with write access to change the file');
	equal(fs.readfile(file), before, 'nothing was written');

	// The name of the secret can be masked along with it.
	for (let row in [ '/* "password"\n */\n  #true ,\n#// = 5\n#\n##   "secret":\n## "Real99" \t//see',
		'/* "\\u0070assword"\n */\n  #true ,\n#// = 5\n#\n##   "secret":\n## "Real99" \t//see' ]) {
		let found = config.mask_secrets(`{ ${row}\n "a": 1 }`).content;

		equal([ index(found, 'Real99'), match(config.forbidden(ctx, 'dhcp4', found), /masked/) != null ], [ -1, true ], found);
	}

	// Stars that are only there for the looks
	for (let row in [ '/* "password": "x" */\n/********* pools *********/', '// "password": "x"\n/********\n * pools\n ********/', '// the password: see\n// ******** pools' ])
		equal(config.forbidden(ctx, 'dhcp4', `{ ${row}\n "a": 1 }`), null, row);
});

// Kea's lexer allows comments between a name and its colon, and escapes in
// a name; a secret written so is a secret all the same.
test('a secret is masked also behind comments and escapes', () => {
	let text = '{ "DhcpDdns": { "tsig-keys": [ {\n' +
		'\t"name": "k",\n' +
		'\t"secret" /* the key */ : "c2VjcmV0",\n' +
		'\t"\\u0070assword": # the name is escaped\n\t\t"hunter2",\n' +
		'\t"user-password"\n\t// a line comment\n\t: "p4ss",\n' +
		'\t"comment": "\\"password\\": text in a value is not a member"\n' +
		'} ] } }\n' +
		'// "password": "old-one", left in a comment\n';
	let masked = config.mask_secrets(text);

	equal(masked.masked, 3);

	for (let secret in [ 'c2VjcmV0', 'hunter2', 'p4ss', 'old-one' ])
		equal(index(masked.content, secret), -1, secret);

	ok(index(masked.content, '"secret" /* the key */ : "' + config.MASK + '"') > 0, 'the layout and comments stay');
	ok(index(masked.content, '// "password": "' + config.MASK + '", left in a comment') > 0, 'a member in a comment is masked');
	ok(index(masked.content, 'text in a value is not a member') > 0);
	equal(config.forbidden(ctx, 'dhcp_ddns', masked.content),
		'a secret in this text is masked; open the page with write access to change the file');
	equal(config.forbidden(ctx, 'dhcp_ddns', text), null);
	equal(config.forbidden(ctx, 'dhcp_ddns', '{ "DhcpDdns": {} } // "secret": "' + config.MASK + '"'),
		'a secret in this text is masked; open the page with write access to change the file',
		'also a mask in a comment is not written back');
	equal(config.mask_secrets('{ "secret": "unterminated'), { content: '{ "secret": "' + config.MASK + '"', masked: 1 });
});

test('an include is allowed only of a *.json or *.conf file directly in the configuration directory', () => {
	const include = path => sprintf('{ "Dhcp4": { <?include "%s"?> } }', path);
	const refused = path => sprintf('the include of %s: only a *.json or *.conf file directly in %s can be included', path, ctx.conf_dir);

	equal(config.forbidden(ctx, 'dhcp4', include(ctx.conf_dir + '/subnets.json')), null);
	equal(config.forbidden(ctx, 'dhcp4', include(ctx.conf_dir + '/kea-dhcp6.conf')), null);

	for (let path in [ '/etc/shadow', '/tmp/x.json', ctx.conf_dir + '/kea-api-password', ctx.conf_dir + '/backups/kea-dhcp4.x.conf',
	                   ctx.conf_dir + '/../x.json', 'kea-dhcp6.conf', ctx.conf_dir + '/.hidden.json' ])
		equal(config.forbidden(ctx, 'dhcp4', include(path)), refused(path), path);

	// A link in the directory, to a file elsewhere or to nothing, and a directory.
	fs.symlink('/etc/passwd', ctx.conf_dir + '/elsewhere.json');
	fs.symlink(ctx.conf_dir + '/missing', ctx.conf_dir + '/dangling.json');
	config.mkdir_p(ctx.conf_dir + '/dir.json', 0o755);

	for (let name in [ 'elsewhere.json', 'dangling.json', 'dir.json' ])
		equal(config.forbidden(ctx, 'dhcp4', include(ctx.conf_dir + '/' + name)), refused(ctx.conf_dir + '/' + name), name);

	fs.unlink(ctx.conf_dir + '/elsewhere.json');
	fs.unlink(ctx.conf_dir + '/dangling.json');
	fs.rmdir(ctx.conf_dir + '/dir.json');

	equal(config.forbidden(ctx, 'dhcp4', '{ <?include /etc/shadow ?> }'), 'an include directive that the application cannot read');
	equal(config.forbidden(ctx, 'dhcp4', include(ctx.conf_dir + '/a.json') + include('/etc/shadow')), refused('/etc/shadow'),
		'every directive of the text is looked at');
});

test('the run_script hook may run a script of Kea\'s script directory only', () => {
	const hook = script => sprintf('{ "Dhcp4": { "hooks-libraries": [ { "library": "/usr/lib/kea/hooks/libdhcp_run_script.so", "parameters": { "name": %J } } ] } }', script);
	const refused = 'the script of the run_script hook: Kea runs scripts from /usr/share/kea/scripts only';

	equal(ctx.scripts_dir, '/usr/share/kea/scripts');
	equal(config.forbidden(ctx, 'dhcp4', hook('/usr/share/kea/scripts/kea-dnsmasq-hosts')), null);

	for (let script in [ '/root/.ssh/id_rsa', '/usr/share/kea/scripts/../../../etc/shadow', '/usr/share/kea/scripts/sub/x',
	                     '/usr/share/kea/scriptsX/y', 'kea-dnsmasq-hosts', null ])
		equal(config.forbidden(ctx, 'dhcp4', hook(script)), refused, `${script}`);

	equal(config.forbidden(ctx, 'dhcp4', '{ "Dhcp4": { "hooks-libraries": [ { "library": "libdhcp_run_script.so" ' + "\n"),
		'the run_script hook in a file the application cannot read');
	equal(config.forbidden(ctx, 'dhcp4', hook('/root/x') + ' // other hooks are not looked at: libdhcp_ha.so'), refused);
});

// Kea's lexer (dhcp4_lexer.ll) takes "<?" for the start of a directive and
// skips blanks and line ends inside it.
test('an include is checked however Kea allows it to be written', () => {
	const refused = sprintf('the include of /etc/shadow: only a *.json or *.conf file directly in %s can be included', ctx.conf_dir);

	for (let text in [
		'{ <? include "/etc/shadow" ?> }',
		'{ <?\ninclude\t"/etc/shadow"\r\n?> }',
		'{ <?include"/etc/shadow"?> }',
		'{ "Dhcp4": {} } // <? include "/etc/shadow" ?> also in a comment'
	])
		equal(config.forbidden(ctx, 'dhcp4', text), refused, text);

	equal(config.forbidden(ctx, 'dhcp4', sprintf('{ "Dhcp4": { <? include "%s/a.json" ?> } }', ctx.conf_dir)), null);
	equal(config.forbidden(ctx, 'dhcp4', '{ <? inclde "/etc/kea/a.json" ?> }'), 'an include directive that the application cannot read');
	equal(config.forbidden(ctx, 'dhcp4', '{ "Dhcp4": { "comment": "<?" } }'), 'an include directive that the application cannot read',
		'any "<?" is taken for a directive');
});

test('an escape does not hide the run_script hook', () => {
	const hook = '{ "library": "/usr/lib/kea/hooks/libdhcp_run_scr\\u0069pt.so", "parameters": { "name": "/root/x" } }';

	equal(config.forbidden(ctx, 'dhcp4', '{ "Dhcp4": { "hooks-libraries": [ ' + hook + ' ] } }'),
		'the script of the run_script hook: Kea runs scripts from /usr/share/kea/scripts only', 'in a text that parses');
	equal(config.forbidden(ctx, 'dhcp4', sprintf('{ "Dhcp4": { <?include "%s/a.json"?>, "hooks-libraries": [ %s ] } }', ctx.conf_dir, hook)),
		'the run_script hook in a file the application cannot read', 'in a text with an include');
});

// Kea trims blanks, tabs and line ends off the path of a hook library
// (PathChecker::validatePath() in Kea 3.0.4).
test('a blank around the path of the library does not hide the run_script hook', () => {
	const refused = 'the script of the run_script hook: Kea runs scripts from /usr/share/kea/scripts only';

	for (let library in [ '/usr/lib/kea/hooks/libdhcp_run_script.so ', '\t/usr/lib/kea/hooks/libdhcp_run_script.so\n',
	                      '/usr/lib/kea/hooks/libdhcp_run_script.so\\u0020' ])
		equal(config.forbidden(ctx, 'dhcp4', sprintf('{ "Dhcp4": { "hooks-libraries": [ { "library": "%s", "parameters": { "name": "/etc/shadow" } } ] } }',
			replace(replace(library, '\t', '\\t'), '\n', '\\n'))), refused, library);
});

// Kea's check and log quote what they could not read, as it is written:
// "Bad escape in "hunter\q2"".
test('what Kea quotes from the files reaches a reader masked', () => {
	let echo = config.context({ ...ctx, validator: (name, file) => ({ valid: false, output: 'Bad escape in ' + fs.readfile(file) }) });
	let ddns = config.path(ctx, 'dhcp_ddns');
	let before = fs.readfile(ddns);
	let extra = ctx.conf_dir + '/peers.json';

	fs.writefile(ddns, '{ "DhcpDdns": { "tsig-keys": [ { "name": "k", "secret": "hunter\\q2" } ], "user-context": { "password": "top\\u0073ecret" } } }');
	fs.writefile(extra, '"basic-auth-password": "included-pw"');

	let reply = config.read_masked(echo, 'dhcp_ddns');

	equal(index(reply.validation, 'hunter'), -1, 'as written');
	ok(index(reply.validation, '"secret": "' + config.MASK + '"') > 0);
	equal(index(config.validate_all(echo).dhcp_ddns.output, 'hunter'), -1, 'in validate');
	equal(config.mask_known(ctx, 'a line with hunter\\q2, top\\u0073ecret, topsecret and included-pw'),
		sprintf('a line with %s, %s, %s and %s', config.MASK, config.MASK, config.MASK, config.MASK),
		'as written, as read, and from a file it may include');
	equal(config.mask_known(ctx, null), null);

	fs.unlink(extra);

	if (before == null)
		fs.unlink(ddns);
	else
		fs.writefile(ddns, before);
});

/* ---- the lock around changes of a file ------------------------------------ */

test('the lock is taken for a save and given back afterwards', () => {
	equal(ctx.lock_file, root + '/var/run/luci-app-kea/config.lock');

	let inner = null;

	equal(config.locked(ctx, () => {
		// Inside, another holder is refused at once.
		let other = fs.open(ctx.lock_file, 'a');

		inner = other.lock('xn');
		other.close();

		// A call from inside runs at once: the lock belongs to the process.
		return config.locked(ctx, () => 'nested');
	}), 'nested');

	equal(inner, null, 'the lock was held');

	let after = fs.open(ctx.lock_file, 'a');

	equal(after.lock('xn'), true, 'and given back');
	after.lock('u');
	after.close();
});

// In a directory anyone can write to, another user could take the lock
// first or put a pipe in its place.
test('the lock is kept in a directory only its owner can change', () => {
	equal(mode(root + '/var/run/luci-app-kea'), '700', 'made for its owner alone');

	config.mkdir_p(root + '/var/shared', 0o755);
	fs.chmod(root + '/var/shared', 0o1777);
	fs.symlink(root + '/var/run/luci-app-kea', root + '/var/linked');

	for (let dir in [ root + '/var/shared', root + '/var/linked' ])
		equal(config.locked(config.context({ ...ctx, lock_file: dir + '/config.lock' }), () => 'held'),
			{ result: false, error: 'the lock directory ' + dir + ' is not a directory only its owner can change' }, dir);
});

test('a save waits for another holder of the lock, and gives up', () => {
	let hasty = config.context({ ...ctx, lock_wait: 300 });
	let holder = fs.open(ctx.lock_file, 'a');
	let before = fs.readfile(file);

	equal(holder.lock('x'), true);

	let result = config.save(hasty, 'dhcp4', body(9000));

	holder.lock('u');
	holder.close();

	equal(result, { result: false, error: 'another change of the Kea configuration is in progress' });
	equal(fs.readfile(file), before, 'nothing was written');
	equal(config.save(hasty, 'dhcp4', body(9000)).result, true, 'it works once the lock is free');
});

test('the lock is given back when the function fails', () => {
	let failed = false;

	try {
		config.locked(ctx, () => die('broken'));
	}
	catch (e) {
		failed = index(e.message, 'broken') >= 0;
	}

	equal(failed, true, 'the error reaches the caller');

	let probe = fs.open(ctx.lock_file, 'a');

	equal(probe.lock('xn'), true);
	probe.lock('u');
	probe.close();
	equal(config.locked(ctx, () => 'again'), 'again', 'and the next call is not taken for a nested one');
});

test('write_private and mkdir_p', () => {
	equal(config.mkdir_p(root + '/a/b/c', 0o750), true);
	equal(config.mkdir_p(root + '/a/b/c', 0o750), true);
	equal(config.write_private(root + '/a/b/c/secret', 'x'), true);
	equal(mode(root + '/a/b/c/secret'), '600');
	equal(config.write_private(root + '/missing/dir/file', 'x'), false);
	equal(config.shellquote("it's"), "'it'\\''s'");
});

test('content made from an older file does not undo what came since', () => {
	config.save(ctx, 'dhcp4', body(1));

	let base = config.read(ctx, 'dhcp4').revision;

	equal(config.save(ctx, 'dhcp4', body(2), base).result, true);

	let late = config.save(ctx, 'dhcp4', body(9), base);

	equal([ late.result, late.changed ], [ false, true ]);
	equal(fs.readfile(file), body(2));

	let again = config.save(ctx, 'dhcp4', body(2), config.read(ctx, 'dhcp4').revision);

	equal(again.revision, config.revision(file));
	equal(config.save(ctx, 'dhcp4', body(2), '').result, true, 'without a base it is not looked at');
});

test('a same-size edit in place within one second invalidates a save', () => {
	let base = config.save(ctx, 'dhcp4', body(11)).revision;
	let stamp = fs.stat(file).mtime;

	fs.writefile(file, body(22));
	system('touch -d @' + stamp + ' ' + file);
	equal(config.save(ctx, 'dhcp4', body(33), base).changed, true);
	equal(fs.readfile(file), body(22));
	equal(config.read_masked(ctx, 'dhcp4').revision, null);
});

test('the backup of the current file survives a backwards clock step', () => {
	for (let i = 0; i < ctx.backup_keep; i++) {
		now++;
		config.save(ctx, 'dhcp4', body(i));
	}

	now -= 3600;

	let saved = config.save(ctx, 'dhcp4', body(99));

	ok(saved.backup in backups());
	equal(length(backups()), ctx.backup_keep);
	equal(config.restore(ctx, 'dhcp4', saved.backup).result, true);
	equal(fs.readfile(file), body(ctx.backup_keep - 1));
});

test('an edit during validation is detected before replacement', () => {
	let base = config.save(ctx, 'dhcp4', body(11)).revision;
	let changed = { ...ctx, validator: () => {
		fs.writefile(file, body(22));
		return { valid: true, output: '' };
	} };

	equal(config.save(changed, 'dhcp4', body(33), base).changed, true);
	equal(fs.readfile(file), body(22));
});

test('a secret somebody forgot to quote is masked as well', () => {
	let text = '{ "DhcpDdns": { "tsig-keys": [ { "name": "k", "secret": Bare99 }, { "secret" : two words 7 , "a": 1 } ],\n' +
		'\t// "password": Commented99\n\t"key-password": 12345\n, "secret": null, "secret-file": plain, "port": 53001 } }';
	let masked = config.mask_secrets(text);

	equal(masked, { masked: 4, content: replace(replace(replace(replace(text, 'Bare99', config.MASK), 'two words 7', config.MASK),
		'Commented99', config.MASK), '12345', config.MASK) });
	fs.writefile(config.path(ctx, 'dhcp_ddns'), text);

	let reply = config.read_masked(ctx, 'dhcp_ddns');

	for (let secret in [ 'Bare99', 'two words', 'Commented99', '12345' ])
		equal(index(sprintf('%J', reply), secret), -1, secret);

	// Nor is it written back
	equal(config.save(ctx, 'dhcp_ddns', reply.content, config.revision(config.path(ctx, 'dhcp_ddns'))).result, false);
	equal(fs.readfile(config.path(ctx, 'dhcp_ddns')), text);

	// Also when only a comment has it, which Kea does not mind
	text = '{ "DhcpDdns": { "port": 53001 // "password": Commented99\n } }';
	fs.writefile(config.path(ctx, 'dhcp_ddns'), text);
	reply = config.read_masked(ctx, 'dhcp_ddns');
	equal(index(reply.content, 'Commented99'), -1);

	equal(index(config.mask_known(ctx, 'unexpected Commented99', text), 'Commented99'), -1);

	let saved = config.save(ctx, 'dhcp_ddns', reply.content, config.revision(config.path(ctx, 'dhcp_ddns')));

	equal(saved.result, false);
	ok(index(sprintf('%J', saved), 'masked') >= 0, sprintf('%J', saved));
	equal(fs.readfile(config.path(ctx, 'dhcp_ddns')), text);

	// Or behind a member without its comma
	equal(config.mask_secrets('{ "port": 1 "x": 2 "secret": Bare99 }').content,
		`{ "port": 1 "x": 2 "secret": ${config.MASK} }`);
});

test('a secret nobody quoted is found by its name as Kea reads it, wherever its value stands', () => {
	const M = config.MASK;

	for (let row in [
		// The name with an escape, in a member and in a comment
		[ '{ "\\u0070assword": Plain1 }', `{ "\\u0070assword": ${M} }`, 1 ],
		[ '{} // "\\u0070assword": Plain1\n', `{} // "\\u0070assword": ${M}\n`, 1 ],
		[ '{} // "\\u0070assword": "Plain1"\n', `{} // "\\u0070assword": "${M}"\n`, 0 ],
		// No secret at all, with a remark on it
		[ '{ "password": null // not set\n}', '{ "password": null // not set\n}', 0 ],
		[ '{ "password": null /* none */, "x": 1 }', '{ "password": null /* none */, "x": 1 }', 0 ],
		[ '{ "password": nullify }', `{ "password": ${M} }`, 1 ],
		// Behind a remark, which stays only in front of a value in quotes
		[ '{ "password": // below\n "Plain1" }', `{ "password": // below\n "${M}" }`, 1 ],
		[ '{ "password": // below\n Plain1 }', `{ "password": ${M} }`, 1 ],
		[ '{ "password": /* two\n lines */ Plain1 }', `{ "password": ${M} }`, 1 ],
		// To Kea this is a comment, and to the one who wrote it a password
		[ '{ "x": 1, "password": #Plain1\n}', `{ "x": 1, "password": ${M}\n}`, 1 ],
		// Quotes in the value, and one too many before the name
		[ '{ "password": Pl"ai"n1, "x": 2 }', `{ "password": ${M} }`, 1 ],
		[ 'x" "secret": Plain1\n', `x" "secret": ${M}\n`, 1 ]
	])
		equal(config.mask_secrets(row[0]), { content: row[1], masked: row[2] }, row[0]);

	equal(index(config.mask_secrets('{ "password": #Plain1,\n "x": 1 }').content, 'Plain1'), -1);

	// A long line without commas, which a call for each member would not end
	let line = '{ ';

	for (let i = 0; i < 3000; i++)
		line += `"k${i}": ${i} `;

	equal(substr(config.mask_secrets(line + '"secret": Plain1 }').content, -13), `": ${M} }`);
});

test('quotes in a comment do not tell where a value is', () => {
	// Valid, with the secret in quotes or none: only the secret is replaced, and
	// what is in quotes next to it, which may be the one of before.
	for (let file in [
		[ '{ "basic-auth-password": // see "HA" tab\n "Real99" }', '{ "basic-auth-password": // see "********" tab\n "********" }' ],
		[ '{ "secret" /* "a" */ : /* it"s */ "Real99", "x": 1 }', '{ "secret" /* "********" */ : /* it"s */ "********", "x": 1 }' ],
		[ '{ "PASSWORD": "Real99", "Key-SECRET": "Real98" }', '{ "PASSWORD": "********", "Key-SECRET": "********" }' ],
		[ '{ "key-secret": /* unset */ null }', null ],
		[ '{ "key-secret": // not "set"\n null, "x": 1 }', '{ "key-secret": // not "********"\n null, "x": 1 }' ],
		[ '{ "password": /* of */ { "x": "Real98" } }', null ]
	]) {
		equal(config.mask_secrets(file[0]).content, file[1] ?? file[0]);
		equal(config.mask_known(ctx, 'http://10.0.0.1:8001/ null', file[0]), 'http://10.0.0.1:8001/ null', file[0]);
	}

	for (let content in [ '{ "password": // "hint"\n Bare99\n }', '{ "password": /* "hint" */\n Bare99, "x": 1 }',
		'{ "password": # it"s below\n // "here"\n Bare99 }', '{ "password" // "a"\n : Bare99 }',
		'{ "PASSWORD": // below\n Bare99 }', '{ "x": 1 /* "password": Bare99 */ }', '{ "x": 1 /* "password": #Bare99 */\n }' ]) {
		let found = config.mask_secrets(content);

		equal([ index(found.content, 'Bare99'), found.masked > 0 ], [ -1, true ], content);
		equal(config.mask_secrets(found.content), { content: found.content, masked: 0 }, 'once');
		equal(config.mask_known(ctx, 'got Bare99 at http://10.0.0.1:8001/', content), 'got ******** at http://10.0.0.1:8001/',
			content);
	}
});

test('in a text that is no JSON a secret is hidden wherever the quotes are', () => {
	for (let content in [ '{ "password: "Bare99" }', '{ PASSWORD: Bare99 }', '{ password": "Bare99" }', '{ password: Bare99 }',
		'{ "password": "Bare99 }', '{ "password": Bare99" }', '{ "password" "Bare99" }', '{ "password"= "Bare99" }',
		'{ "password"": "Bare99" }', '{ "a": "b, "password": "Bare99" }', '{ "a": b", "password": "Bare99" }',
		'{ "secret": "a\n, "password": Bare99 }', '{ "key-secret": \'Bare99\' }', '{ /* "password": "Bare99" }',
		'{ "x": 1 "password": // "a"\n "Bare99" ', '{ "password" // a\n "" // b\n "Bare99" }',
		'{ "password= // a\n : "Bare99" }', '{ "password" // a\n " // b\n "Bare99" }', '{ "password": "Bare99/* a */ }',
		'{ "a: 1, // "password" // "b"\n// : "Bare99"\n}', '{ password #\n:\n"Bare99", "a": 1 }' ]) {
		equal(index(config.mask_secrets(content).content, 'Bare99'), -1, content);
		equal(index(config.mask_known(ctx, 'got Bare99 in it', content), 'Bare99'), -1, content);
	}

	for (let content in [ '{ "password": "a"Bare99" }', '{ "password": ""Bare99" }', '{ "password": "a, Bare99\n }' ])
		equal(index(config.mask_secrets(content).content, 'Bare99'), -1, content);

	equal(config.mask_secrets('{ "password": ""\n "next": "Name99" }').content, '{ "password": "********"\n "next": "Name99" }');
	equal(config.mask_secrets('{ "password": "secret": "Bare99" }').content, '{ "password": "********" }');

	// What may still be the value goes, up to a line that begins with another member.
	equal(config.mask_secrets('{\n"a" 1,\n"password": Ba"re, 99", "b": 2,\n"c": 3,\n"d": 4 }').content,
		'{\n"a" 1,\n"password": ********,\n"c": 3,\n"d": 4 }');

	// Not what only sounds like one
	for (let content in [ '{ // the password is not here\n "a": 1 "b": 2 }', '{ "a": "the password of the lab" "b": 2 }',
		'{ "password-file": "Name99", }}', '{ "secrets": "Name99", }}', '{ "passwords" "Name99" }',
		'{ "password": null, "a" "Name99" }', '{ "type": "password", "a": "Name99" "b" }' ])
		equal(config.mask_secrets(content), { content, masked: 0 });

	equal(config.mask_secrets('{ "password": "********", "a" 1 }').content, '{ "password": "********", "a" 1 }');
});

test('many names of secrets in comments take no longer than others', () => {
	let line = '// "password": //';
	let found = config.mask_secrets('{\n' + join('\n', map(split(sprintf('%4000s', ''), ''), () => line)) + '\n}');

	equal(found.masked, 4000);

	// The same in a comment of its own, in which it is one name after the other
	let start = clock(true);

	line = '// // "password": //';
	found = config.mask_secrets('{\n' + join('\n', map(split(sprintf('%2000s', ''), ''), () => line)) + '\n}');
	equal(found.masked, 2000);

	let whole = clock(true)[0] - start[0];

	ok(whole < 8, `${whole} seconds`);
	equal(config.mask_secrets('{ "password": "x", "a": "' + sprintf('%60000s', '') + 'b" }').masked, 1);
});

test('mask_known hides URL passwords, unquoted and underscore secrets without expanding MASK', () => {
	let content = '{ "Dhcp4": { "a-password": "LongSecret99", "b-password": "*", "basic_auth_password": "UndSec99", "secret": UnquotedSec99, "url": "http://admin:UrlPass99@10.0.0.1:8001/" } }';
	let url_out = config.mask_known(ctx, 'invalid port UrlPass99@10.0.0.1 in http://admin:UrlPass99@10.0.0.1:8001/', content);
	let unq_out = config.mask_known(ctx, 'unexpected identifier: UnquotedSec99', content);
	let und_out = config.mask_known(ctx, 'bad key UndSec99', content);
	let star_out = config.mask_known(ctx, 'error in LongSecret99 here', content);

	equal(index(url_out, 'UrlPass99'), -1, url_out);
	equal(index(unq_out, 'UnquotedSec99'), -1, unq_out);
	equal(index(und_out, 'UndSec99'), -1, und_out);
	equal(star_out, 'error in ' + config.MASK + ' here');
	equal(config.mask_known(ctx, 'bad string Open99 here', '{ "a": { "secret": "Open99 } }\n'), 'bad string ' + config.MASK + ' here');
});

test('the password in a URL is a secret in what a reader sees, too', () => {
	let masked = config.mask_secrets('{ "url": "http://admin:UrlPass99@10.0.0.1:8001/", "other": "http://10.0.0.1:8001/a@b" }');

	equal(masked, { content: '{ "url": "http://admin:' + config.MASK + '@10.0.0.1:8001/", "other": "http://10.0.0.1:8001/a@b" }',
		masked: 1 });
});

test('a secret in a comment is hidden up to the end of the comment and no further', () => {
	const M = config.MASK;

	for (let row in [
		// What looks like another comment in it is the value.
		[ '{ "a": [\n// "password": // Real99\n"br-lan" ] }', `{ "a": [\n// "password": ${M}\n"br-lan" ] }` ],
		[ '{ "a": [\n// "password": #Real99\n"br-lan" ] }', `{ "a": [\n// "password": ${M}\n"br-lan" ] }` ],
		[ '{ "a": [\n# "secret":\t/* Real99\n/* ok */ "br-lan" ] }', `{ "a": [\n# "secret":\t${M}\n/* ${M} */ "br-lan" ] }` ],
		[ '{ /* "password": Real99 */ "a": 1 }', `{ /* "password": ${M} */ "a": 1 }` ],
		[ '{ /* "password": Real99*/ "a": 1 }', `{ /* "password": ${M}*/ "a": 1 }` ],
		[ '{ /*\n "password": "Real99\n "user": 1 */ "a": 1 }', `{ /*\n "password": ${M}\n "user": 1 */ "a": 1 }` ],
		[ '{ /* "password": Real99, "user": "x" */ "a": 1 }', `{ /* "password": ${M}, "user": "x" */ "a": 1 }` ],
		[ '{ // "password": "a\\"Real99"\n"a": 1 }', `{ // "password": "${M}"\n"a": 1 }` ],
		[ '{ // "password": "a"Real99"\n"a": 1 }', `{ // "password": "${M}"\n"a": 1 }` ],
		[ '{ "password": /* "password": Real98 */ "Real99" }', `{ "password": /* "password": ${M} */ "${M}" }` ],
		[ '{ /* "password": "Real99 */ "a": 1 }', `{ /* "password": ${M} */ "a": 1 }` ],
		[ '{ // "password": "a\\", Real99"\n"a": 1 }', `{ // "password": "${M}"\n"a": 1 }` ],
		[ '{ "a": /* "password": "Real99 */ "" }', `{ "a": /* "password": ${M} */ "" }` ],
		// Commented out line by line
		[ '{\n# "password":\n#"Real99"\n"b": 2 }', `{\n# "password":\n#"${M}"\n"b": 2 }` ],
		[ '{\n// "password":\n//   "Real99",\n// "a": 1\n"b": 2 }', `{\n// "password":\n//   "${M}",\n// "a": 1\n"b": 2 }` ],
		[ '{\n# "password":\n\t# Real99\n"b": 2 }', `{\n# "password":\n\t# ${M}\n"b": 2 }` ],
		// An empty comment right in front of it, and one in which only a sign is
		[ '{ "a": 1,\n#\n"password": "Real99" }', `{ "a": 1,\n#\n"password": "${M}" }` ],
		[ '{ "a": 1, "password":\n#\n"Real99" }', `{ "a": 1, "password":\n#\n"${M}" }` ],
		[ '{ "a": 1, "password"\n#\n://\n"Real99" }', `{ "a": 1, "password"\n#\n://\n"${M}" }` ],
		// Nothing to hide
		[ '{ /* "password": */ "a": 1 }', null ],
		[ '{ // "password":\n"a": "b" }', null ],
		[ '{ // "password"\n"a": "b" }', null ],
		[ '{ // "password":\n"a": /* "x" */ "b" }', null ],
		[ '{ // "password": {\n"a": "b" }', null ],
		[ '{ // "password":\n"a": "b" // "c"\n}', null ],
		[ '{ /* "password": */ // Real99\n"a": "b" }', `{ /* "password": */ // ${M}\n"a": "b" }` ],
		[ '{ /* "password": */ // "x": "y"\n"a": "b" }', null ],
		[ '{\n// "password":\n// "user": "x"\n"a": "b" }', null ],
		[ '{ /* the "password" is "x" */ "a": "b" }', null ],
		[ '{ // "password": null\n"a": "b" }', null ]
	]) {
		let found = config.mask_secrets(row[0]);

		equal(found.content, row[1] ?? row[0], row[0]);
		equal(jsonc.parse(found.content).error, null, found.content);

		if (row[1])
			equal(index(config.mask_known(ctx, 'bad Real99 on br-lan', row[0]), 'Real99'), -1, row[0]);
	}
});

test('a comment in a member that is commented out does not show its value', () => {
	const M = config.MASK;

	for (let row in [
		// In front of the value or of the colon, in any kind of comment. It may be
		// what the value was, and nobody can tell.
		[ '/* "password": // old db\n "Real99" */', `/* "password": ${M}\n "${M}" */` ],
		[ '/* "password" # old db\n : "Real99" */', `/* "password" ${M}\n : "${M}" */` ],
		[ '/* "password": // one\n // two\n\n "Real99", "user": "bob" */', `/* "password": ${M}\n ${M}\n\n "${M}" */` ],
		[ '// "password": // note\n// "Real99"', `// "password": ${M}\n// "${M}"` ],
		[ '# "password" // note\n# : "Real99"', `# "password" ${M}\n# : "${M}"` ],
		[ '// "password": /* a, b */ "Real99"', `// "password": ${M}` ],
		[ '# "password" /* a,\n# b */ : "Real99"', `# "password" ${M},\n# ${M}` ],
		[ '/**\n * "password": // old\n * "Real99"\n */', `/**\n * "password": ${M}\n * "${M}"\n */` ],
		[ '//// "password":\n//// "Real99"', `//// "password":\n//${M}` ],
		[ '/* "password" = "Real99" // was "Real99" */', `/* "password" = "${M}" // was "${M}" */` ],
		[ '/* "password": Real99 *//* "b": "keep" */', `/* "password": ${M} *//* "b": "keep" */` ],
		[ '/* "password": // */ /* "Real99" */', `/* "password": ${M} */ /* "${M}" */` ],
		// In the next comment, of another kind
		[ '// "password":\n/* "Real99" */', `// "password":\n/* "${M}" */` ],
		[ '/* "password": */ /* Real99 */', `/* "password": */ /* ${M} */` ],
		// The comment is the value, as far as one can tell.
		[ '/* "password": // Real99\n "user": "bob" */', `/* "password": ${M}\n "user": "bob" */` ],
		[ '// "password": // Real98, Real99\n// // Real97\n// "user": "bob"', `// "password": ${M}\n// ${M}\n// "user": "bob"` ],
		// A value it had before
		[ '/* "password": // was "Real98"\n "Real99" */', `/* "password": ${M}\n "${M}" */` ],
		[ '// "password": "Real99", // was "Real98"', `// "password": "${M}", // was "${M}"` ],
		[ '// "password": "Real99",\n//  "Real98",\n// "user": "bob"', `// "password": "${M}",\n//  "${M}",\n// "user": "bob"` ],
		[ '// "password": null // "Real99"', `// "password": null // "${M}"` ],
		[ '"password": // "Real98",\n "Real99",', `"password": // "${M}",\n "${M}",` ],
		[ '"password" /* "Real98" */ : "Real99" /* "Real97" */,', `"password" /* "${M}" */ : "${M}" /* "${M}" */,` ],
		[ '"password": "Real99", // was "Real98"', `"password": "${M}", // was "${M}"` ],
		[ '"password": "Real99",\n// "Real98",\n', `"password": "${M}",\n// "${M}",\n` ],
		// What is no member, and is one to the one who wrote it
		[ "// 'password': 'Real99'", `// 'password': ${M}` ],
		[ '# the password: Real99', `# the password: ${M}` ],
		[ '// "\\"password\\": \\"Real99\\""', `// "\\"password\\": ${M}` ],
		// Stars in front of the lines, in whatever manner
		[ '/*\n*"password": // a\n*"Real99"\n*/', `/*\n*"password": ${M}\n*"${M}"\n*/` ],
		[ '/*\n ** "password":\n **\n ** "Real99"\n **/', `/*\n ** "password":\n **\n ** "${M}"\n **/` ],
		[ '/*\n * "password"\n *\n *: "Real99"\n */', `/*\n * "password"\n *\n *: "${M}"\n */` ],
		[ '/*\n * "password":\n *Real99\n */', `/*\n * "password":\n *${M}\n */` ],
		// The ends of the lines of another system
		[ '// "password": "Real99",\r\n// "Real98"\r\n', `// "password": "${M}",\r\n// "${M}"\r\n` ],
		[ '"password": "Real99",\r\n// "Real98"\r\n', `"password": "${M}",\r\n// "${M}"\r\n` ],
		[ '// "password": // a\r\n// "Real99"\r\n', `// "password": ${M}\r\n// "${M}"\r\n` ],
		// One secret in the remark on another one
		[ '/* "password":\n// "secret": Real98\n "Real99" */', `/* "password":\n${M}\n "${M}" */` ],
		[ '/* "password": // "secret": // a\n// "Real98"\n "Real99" */', `/* "password": ${M}\n${M}\n "${M}" */` ],
		// One member in more than one comment, with others between
		[ '/* "secret" */ // note\n/* : "Real99" */', `/* "secret" */ // ${M}\n/* : "${M}" */` ],
		[ '# "secret"\n#\n/*** note */\n// : // "Real98"\n# "Real99"', `# "secret"\n#\n/*** ${M} */\n// : ${M}\n# "${M}"` ],
		[ '/* "secret" */ /* a */ /* : */ // b\n// Real99', `/* "secret" */ /* ${M} */ /* : */ // ${M}\n// ${M}` ],
		[ '// // "secret" /* a */\n// /* b */ : "Real99"\n// "user": "bob"', `// // "secret" ${M}\n// ${M}\n// "user": "bob"` ],
		// Another member stays.
		[ '"password": "Real99", // "user": "bob"', `"password": "${M}", // "user": "bob"` ],
		[ '"password": "Real99",\n// see "HA" tab\n', `"password": "${M}",\n// see "${M}" tab\n` ],
		[ '"password": "Real99", // "nets": [\n// "br-lan" ]\n', `"password": "${M}", // "nets": [\n// "br-lan" ]\n` ]
	]) {
		let content = `{ ${row[0]}\n"interfaces": [ "br-lan" ] }`;
		let found = config.mask_secrets(content).content;

		equal(jsonc.parse(content).error, null, content);
		equal(found, `{ ${row[1]}\n"interfaces": [ "br-lan" ] }`, content);
		equal(jsonc.parse(found).error, null, found);
		equal(config.mask_secrets(found).content, found, 'once');
		ok(config.save(ctx, 'dhcp_ddns', found).result === false, 'nor is it written back');
	}

	// Kea quotes no comments. What is next to a secret is not looked for in the log.
	equal(config.mask_known(ctx, 'HA is on, see the wiki', '{ "password": // see "HA"\n "Real99" } // password: see the wiki'),
		'HA is on, see the wiki');
	equal(config.mask_known(ctx, 'bad Real99', '{ /* "password": // see "HA"\n "Real99" */ }'), `bad ${M}`);

	// Nor is a word of a language, where nobody can tell what is the value.
	equal(config.mask_known(ctx, 'the server is old, bad Real98 Real99 x9yz', '{ /* "password": // server x9yz\n // "secret": Real98\n "Real99" */ }'),
		`the server is old, bad ${M} ${M} ${M}`);

	// Between quotes there may be a comment as well when one is missing.
	equal(index(config.mask_secrets('{ "a": "b, /* "password": // "x"\n Real99 */ "c": 1 }').content, 'Real99'), -1);
});

test('a comment that ends with two stars hides nothing and shows nothing', () => {
	const M = config.MASK;

	for (let row in [
		[ '{ /** the db **/ "password": "Real99", /* x */ "a": 1 }', `{ /** the db **/ "password": "${M}", /* x */ "a": 1 }` ],
		[ '{ /** "password": "Real99" **/ "a": 1, /* x */ "b": 2 }', `{ /** "password": "${M}" **/ "a": 1, /* x */ "b": 2 }` ],
		[ '{ "a": 1, "password": "Real99" /***/ }', `{ "a": 1, "password": "${M}" /***/ }` ]
	]) {
		equal(config.mask_secrets(row[0]).content, row[1]);
		equal(jsonc.parse(row[1]).config.a, 1);
	}
});

// What the texts made at random for this found, shortened
test('in a comment a secret is hidden whatever is around it', () => {
	const M = config.MASK;

	for (let row in [
		// Other quotes, no colon, or one further down
		[ '/* "password" \'Real99\' */', `/* "password" ${M} */` ],
		[ `/* "password" ${M}Real99 */`, `/* "password" ${M} */` ],
		[ '/* "password"\n// old\n// : "Real99"\n*/', `/* "password"\n${M}\n${M}\n*/` ],
		[ '/* "password" * //: "Real99" */', `/* "password" ${M} */` ],
		[ '// password: //\n//* Real99\n', `// password: ${M}\n//${M}\n` ],
		// The next member is no secret, unless a comment goes on over its line
		[ '/* "password" x\n"user":\n: "bob" */', '/* "password" x\n"user":\n: "bob" */' ],
		[ '/* "password": /* "x\n"user": "Real99" */', `/* "password": ${M}\n"${M}" */` ],
		[ '// "password": /* x\n// "user": 1 */ Real99\n', `// "password": ${M}\n// ${M}\n` ],
		// or it is one, too
		[ '/* "password"\n"secret": [ "Real99" ] */', `/* "password"\n${M} */` ],
		[ '/* "password":\n"password":"Real99"} password{ */', null ],
		[ '/* "password":\n"secret": "Real99" */', null ],
		[ '// "password": "the old": // Real99\n', null ],
		[ '/* "password": "password" /*\n= \'Real99\' */', null ],
		// In words
		[ '// password: /* old */ "Real99"\n', `// password: /* old */ "${M}"\n` ],
		[ '// the password was "Real99" then\n', `// the password was "${M}" then\n` ],
		[ '/* "no password here", "user" */', '/* "no password here", "user" */' ],
		// The stars do not end the comment, and those that do stay.
		[ '/* "password": Real99//x] */', `/* "password": ${M} //x] */` ],
		[ '/* "password": Real99 *********/', `/* "password": ${M}*/` ]
	]) {
		let content = `{ ${row[0]} "a": 1 }`;
		let found = config.mask_secrets(content).content;

		equal([ jsonc.parse(content).error, jsonc.parse(found).error ], [ null, null ], content);
		equal(index(found, 'Real99'), -1, content);

		if (row[1])
			equal(found, `{ ${row[1]} "a": 1 }`, content);
	}

	// Two slashes in a name
	equal(config.mask_secrets('{ "x//y-password": # Real99 }\n"Real98"').content, `{ "x//y-password": ${M}\n"${M}"`);

	// A message keeps the words of a language, and those too short to tell anything.
	equal(config.mask_known(ctx, 'the wInTer key of x and y', '{ // "password": // the wInTer key\n// "x"\n "a": 1 }'),
		`the ${M} key of x and y`);
});

test('one error in a file does not show a secret, wherever it is', () => {
	for (let text in [
		// The name with escapes, and a quote is missing
		'{ "\\u0070assword: "Real99" }', '{ "p\\u0061ssw\\u006Frd": "Real99 }', '{ "key-\\u0053e\\u0063ret" "Real99" }',
		// In a comment, or around one
		'{ "a": x, // "password": // Real99\n"b": "c" }', '{ "a": x, /* "password": Real99 */ "b": "c" }',
		'{ "a": x, "password": /* "secret": Real99 */ "Real99" }', '{ "a": x, "password"/* "secret": #Real99\n */: true }',
		'{ "a": x, /* "secret": "b"\t*/"password": # it"s\nReal99 }',
		// More than one line in a string
		'{ "a": x, "password": "a\\", Real99" }', '{ password": "a\\", Real99" }',
		'{ "url": http://x/, "password":\n "Real99" }',
		'{ "a": "x", "password": "Real99\n, "b": "c" }', '{ "password": "a\\"b" Real99 }'
	])
		equal(index(config.mask_secrets(text).content, 'Real99'), -1, text);

	equal(config.mask_secrets('{ "a": x, "b": "\\u0041", "c": "\\u0070ass" }').masked, 0);

	// One value may begin in another one. Nothing else is lost or doubled then.
	for (let text in [ '"password": secret": "Real99"', '"password": x "secret": Real99', '"password": "Real98, "secret": # c\n"Real99"' ])
		equal(config.mask_secrets(`{ "a": 1,\n${text},\n"b": 1 }`).content,
			`{ "a": 1,\n"password": ${config.MASK},\n"b": 1 }`, text);

	// A quote or a colon that is lost, with a comment between
	for (let text in [ '"password // see "HA" tab\n"Real99"', '"password \n"Real99"', '"password" // a\n, "Real99"',
		'"password" // a\n,""Real99"', '"password": /* "x": 1 */ "Real99=,url79"\n:1', '"password":"Real99, name4": /* "x" */\nnull' ]) {
		let content = `{ "a": 1,\n${text},\n"b": 1 }`;

		equal(index(config.mask_secrets(content).content, 'Real99'), -1, content);
		equal(index(config.mask_known(ctx, 'got Real99 in it', content), 'Real99'), -1, content);
		equal(config.mask_known(ctx, 'http://10.0.0.1:8001/ line 4.13 br-lan', content), 'http://10.0.0.1:8001/ line 4.13 br-lan', content);
	}

	// The address of the partner is no secret, wherever it is.
	equal(config.mask_known(ctx, 'http://10.0.0.1:8001/ got Real99', '{ "secret" "Real99"\n"http://10.0.0.1:8001/" }'),
		`http://10.0.0.1:8001/ got ${config.MASK}`);

	// An address that nothing else stands beside is the value.
	equal(config.mask_known(ctx, 'http://x/Real99 and Real99', '{ /* "password": // was\n "http://x/Real99" */ "a": 1 }'), `${config.MASK} and ${config.MASK}`);
	equal(config.mask_known(ctx, 'got http://x/Real99', '{ "password":\n"http://x/Real99" "a" 1 }'), `got ${config.MASK}`);
});

rm_rf(root);
done();
