'use strict';

// What waits to be applied, against files and processes of the test. Needs the
// ucode "uci" and "ubus" modules, so it runs on OpenWrt.

import * as fs from 'fs';
import { test, equal, ok, tmpdir, rm_rf, mode, done } from '../lib.uc';
import * as changes from 'luci.kea.changes';
import * as config from 'luci.kea.config';
import * as service from 'luci.kea.service';

const root = tmpdir();
const NAMES = { dhcp4: 'dhcp4', dhcp6: 'dhcp6', dhcp_ddns: 'dhcp-ddns', ctrl_agent: 'ctrl-agent' };

config.mkdir_p(root + '/uci', 0o755);
config.mkdir_p(root + '/uci-state', 0o755);

// Processes that stand in for the daemons: { NAME: PID }
let daemons = {};
// What a daemon says of itself: { NAME: arguments }
let says = {};

const ctx = config.context({
	root,
	run_dir: root + '/run',
	uci_dir: root + '/uci',
	uci_savedir: root + '/uci-state',
	validator: () => ({ valid: true, output: '' }),
	service_list: () => {
		let instances = {};

		for (let name, pid in daemons)
			instances[NAMES[name]] = pid ? { running: true, pid } : { running: false };

		return { kea: { instances } };
	},
	control: (name) => says[name] ? { result: 0, arguments: says[name] } : { error: 'connect-failed' }
});

changes.watch(ctx);

function stop(name) {
	if (daemons[name])
		system(`kill ${daemons[name]} 2>/dev/null`);

	delete daemons[name];
}

function start(name) {
	let out = fs.popen('sleep 600 >/dev/null 2>&1 & echo $!');

	stop(name);
	daemons[name] = +trim(out.read('all'));
	out.close();

	// The kernel counts the start in hundredths of a second.
	sleep(30);
}

function write_switches(states) {
	fs.writefile(root + '/uci/kea', join('', map(keys(states), name =>
		`config service '${name}'\n\toption disabled '${states[name] ? 0 : 1}'\n\n`)));
}

const text = n => sprintf('{ "Dhcp4": { "valid-lifetime": %d } }\n', n);
const save = (n, name) => equal(config.save(ctx, name ?? 'dhcp4', text(n)).result, true);
const waits = () => map(changes.waiting(ctx), item => `${item.name}:${item.kind}`);
const file = config.path(ctx, 'dhcp4');
const notes = root + '/var/run/luci-app-kea/waiting';

write_switches({ dhcp4: true, dhcp6: false });

test('while a daemon is stopped nothing waits', () => {
	save(100);
	save(200);
	equal(waits(), []);
	equal(fs.lsdir(notes) ?? [], []);
});

test('a file that is saved while its daemon runs waits until the daemon is another process', () => {
	start('dhcp4');
	save(300);
	equal(waits(), [ 'dhcp4:file' ]);
	equal(mode(notes), '700');
	equal(mode(notes + '/dhcp4.was'), '600');

	let item = changes.waiting(ctx, true)[0];

	equal([ item.was, item.now, item.path, item.revision, item.warnings ],
		[ text(200), text(300), file, config.revision(file), [] ]);
	equal(changes.waiting(ctx)[0], { name: 'dhcp4', kind: 'file' }, 'nothing of the texts for a reader');

	start('dhcp4');
	equal(waits(), []);
	equal(fs.lsdir(notes) ?? [], [], 'the note is gone');
});

test('of several changes the daemon still has the text before the first one', () => {
	save(400);
	save(500);
	equal(changes.waiting(ctx, true)[0].was, text(300));

	// Applied from elsewhere, and changed again
	start('dhcp4');
	save(600);
	equal(changes.waiting(ctx, true)[0].was, text(500));

	// Changed back by hand
	save(500);
	equal(waits(), []);
});

test('Kea says itself that it has read its files since', () => {
	let kea = reload => ({ uptime: 1, reload, pid: daemons.dhcp4 });

	start('dhcp4');
	sleep(1500);
	save(700);
	says.dhcp4 = kea(1);
	equal(waits(), [ 'dhcp4:file' ], 'that was before the change');
	sleep(2500);

	// Somebody sent config-reload.
	says.dhcp4 = { uptime: 4, reload: 0 };
	equal(waits(), []);

	// The clock was set back by an hour: what Kea says of times is worth nothing.
	save(800);
	says.dhcp4 = { uptime: -3596, reload: -3600 };
	sleep(1500);
	equal(waits(), [ 'dhcp4:file' ]);
	says = {};
});

test('after a reload by the application nothing waits', () => {
	equal(waits(), [ 'dhcp4:file' ]);
	changes.applied(ctx);
	equal(waits(), []);
});

test('a change is taken back, with a backup of what was saved', () => {
	let revision = config.revision(file);

	save(900);

	// Somebody changed the file since the user looked.
	equal(changes.revert(ctx, { dhcp4: revision }), { result: false, error: 'the file was changed meanwhile', changed: true });
	equal(changes.revert(ctx, {}).changed, true);
	equal(fs.readfile(file), text(900));

	equal(changes.revert(ctx, { dhcp4: config.revision(file) }), { result: true });
	equal(fs.readfile(file), text(800));
	equal(waits(), []);
	equal(fs.readfile(`${ctx.backup_dir}/kea-dhcp4.${config.list_backups(ctx, 'dhcp4').items[0].id}.conf`), text(900));
});

test('what was in the file before goes back also when it could not be saved on a page', () => {
	let masked = '{ "Dhcp4": { "user-context": { "password": "********" } } }\n';

	fs.writefile(file, masked);
	save(1000);
	equal(config.save(ctx, 'dhcp4', masked).result, false);
	equal(changes.revert(ctx, { dhcp4: config.revision(file) }), { result: true });
	equal(fs.readfile(file), masked);
	save(1000);
	changes.applied(ctx);
});

test('a daemon that is switched on or off waits for the next reload', () => {
	equal(changes.set_service(ctx, 'dhcp6', true), { result: true });
	equal(waits(), [ 'dhcp6:on' ]);
	equal(changes.set_service(ctx, 'dhcp6', true), { result: true });
	equal(waits(), [ 'dhcp6:on' ]);
	changes.set_service(ctx, 'dhcp6', false);
	equal(waits(), [], 'and back');

	changes.set_service(ctx, 'dhcp6', true);
	changes.set_service(ctx, 'dhcp4', false);
	equal(waits(), [ 'dhcp4:off', 'dhcp6:on' ]);

	// Applied from elsewhere, one after the other
	start('dhcp6');
	equal(waits(), [ 'dhcp4:off' ]);
	equal(changes.revert(ctx, {}), { result: true });
	equal([ service.services(ctx).dhcp4.enabled, service.services(ctx).dhcp6.enabled ], [ true, true ]);
	equal(waits(), []);
});

test('a switch does not wait when Kea is stopped, nor for a daemon that ended by itself', () => {
	changes.set_service(ctx, 'dhcp6', false);
	equal(waits(), [ 'dhcp6:off' ]);
	stop('dhcp4');
	stop('dhcp6');
	equal(waits(), []);

	start('dhcp4');
	changes.set_service(ctx, 'dhcp6', true);
	daemons.dhcp6 = 0;
	equal(waits(), []);
	delete daemons.dhcp6;
});

test('a note that is damaged is none', () => {
	save(1100);
	fs.writefile(notes + '/dhcp4', '{');
	equal(waits(), []);
	save(1200);
	fs.unlink(notes + '/dhcp4.was');
	equal(waits(), []);
	fs.writefile(notes + '/switches', '[ 1 ]');
	equal(waits(), []);
});

for (let name in keys(daemons))
	stop(name);

rm_rf(root);
done();
