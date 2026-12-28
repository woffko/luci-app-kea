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
// What a daemon says of itself and runs with: { NAME: arguments }
let says = {};
let runs = {};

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
	control: (name, command) => {
		let told = (command?.command ?? command) == 'config-get' ? runs[name] : says[name];

		return told ? { result: 0, arguments: told } : { error: 'connect-failed' };
	}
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

	equal([ item.was, item.now, item.path, item.revision, item.warnings, item.unsure ],
		[ text(200), text(300), file, config.revision(file), [], false ]);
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
	start('dhcp4');
	says.dhcp4 = { uptime: 60, reload: 20 };
	save(700);
	says.dhcp4 = { uptime: 75, reload: 35 };
	equal(waits(), [ 'dhcp4:file' ], 'that was before the change');
	says.dhcp4 = { uptime: 76, reload: 35 };
	equal(waits(), [ 'dhcp4:file' ], 'the seconds are cut off, each on its own');

	// The clock was set, by hours: both numbers go by it
	says.dhcp4 = { uptime: -7120, reload: -7160 };
	equal(waits(), [ 'dhcp4:file' ]);

	// Somebody sent config-reload.
	says.dhcp4 = { uptime: 90, reload: 2 };
	runs.dhcp4 = json(text(700));
	equal(waits(), []);

	// Or gave Kea a configuration that is not the file.
	save(710);
	says.dhcp4 = { uptime: 100, reload: 0 };
	equal(waits(), [ 'dhcp4:file' ]);
	runs.dhcp4 = json(text(710));
	equal(waits(), []);

	save(800);
	says = {};
	equal(waits(), [ 'dhcp4:file' ], 'no answer');
});

test('after a reload by the application nothing waits', () => {
	equal(waits(), [ 'dhcp4:file' ]);
	changes.applied(ctx);
	equal(waits(), []);
});

// What a page sends back of the list it showed
const seen = () => map(changes.waiting(ctx, true), item => ({ name: item.name, kind: item.kind, revision: item.revision }));
const other = { result: false, error: 'the changes that wait are others by now', changed: true };

test('a change is taken back, with a backup of what was saved', () => {
	start('dhcp4');
	save(900);

	let shown = seen();

	save(910);
	equal(changes.revert(ctx, shown), other, 'somebody changed the file since the user looked');
	equal(changes.revert(ctx, []), other);
	equal(changes.revert(ctx, null), other);
	equal(fs.readfile(file), text(910));

	equal(changes.revert(ctx, seen()), { result: true });
	equal(fs.readfile(file), text(800));
	equal(waits(), []);
	equal(fs.readfile(`${ctx.backup_dir}/kea-dhcp4.${config.list_backups(ctx, 'dhcp4').items[0].id}.conf`), text(910));
});

test('all that waits is taken back, or nothing', () => {
	start('dhcp4');
	start('dhcp6');
	equal(config.save(ctx, 'dhcp6', '{ "Dhcp6": { "valid-lifetime": 1 } }').result, true);
	start('dhcp6');
	changes.applied(ctx);
	save(920);

	// One that was not shown
	let shown = seen();

	equal(config.save(ctx, 'dhcp6', '{ "Dhcp6": { "valid-lifetime": 2 } }').result, true);
	equal(changes.revert(ctx, shown), other);
	changes.set_service(ctx, 'dhcp6', true);
	equal(waits(), [ 'dhcp4:file', 'dhcp6:file' ]);

	// One that Kea does not take any more
	shown = seen();
	ctx.validator = name => ({ valid: name != 'dhcp6', output: 'no' });
	equal(changes.revert(ctx, shown), { result: false, error: 'validation failed', validation: 'no' });
	ctx.validator = () => ({ valid: true, output: '' });
	equal(fs.readfile(file), text(920));

	// One that somebody applied meanwhile
	start('dhcp6');
	equal(changes.revert(ctx, shown), other);
	equal(waits(), [ 'dhcp4:file' ]);
	stop('dhcp4');
	equal(changes.revert(ctx, shown), other, 'the next start reads the file');
	equal(fs.readfile(file), text(920));
	stop('dhcp6');
	changes.set_service(ctx, 'dhcp6', false);
	changes.applied(ctx);
});

test('a file that was changed by hand before is no text that Kea runs with', () => {
	start('dhcp4');
	sleep(2100);
	fs.writefile(file, text(930));
	save(940);

	let item = changes.waiting(ctx, true)[0];

	equal([ item.was, item.now, item.unsure ], [ text(930), text(940), true ]);
	equal(changes.revert(ctx, seen()).changed, null);
	equal(fs.readfile(file), text(940), 'nobody has what Kea runs with');
	save(950);
	equal(changes.waiting(ctx, true)[0].unsure, true);

	// The application had Kea read that very file, whatever its time says.
	fs.writefile(file, text(960));
	changes.applied(ctx);
	fs.writefile(fs.dirname(notes) + '/kea-asked', sprintf('%J', { at: 1, files: { dhcp4: config.revision(file) } }));
	save(970);
	equal(changes.waiting(ctx, true)[0].unsure, false);
	changes.applied(ctx);
	start('dhcp4');
});

test('what was in the file before goes back also when it could not be saved on a page', () => {
	let masked = '{ "Dhcp4": { "user-context": { "password": "********" } } }\n';

	fs.writefile(file, masked);
	start('dhcp4');
	save(1000);
	equal(config.save(ctx, 'dhcp4', masked).result, false);
	equal(changes.revert(ctx, seen()), { result: true });
	equal(fs.readfile(file), masked);
	save(1000);
	changes.applied(ctx);
});

test('what is taken back is noted for the service of a pair, which must not count it as an edit of now', () => {
	changes.forget(ctx);
	fs.writefile(file, text(1));
	start('dhcp4');
	stop('dhcp6');
	write_switches({ dhcp4: true, dhcp6: false });
	save(2);

	let from = config.revision(file);

	changes.set_service(ctx, 'dhcp6', true);
	equal(service.taken_back(ctx, 'dhcp4'), null);
	equal(changes.revert(ctx, seen()), { result: true });

	let note = service.taken_back(ctx, 'dhcp4');

	equal(note.from, from);
	equal(split(note.to, ':')[3], split(config.revision(file), ':')[3], 'the same contents');
	note = service.taken_back(ctx, 'services');
	equal([ note.from.dhcp6, note.to.dhcp6 ], [ true, false ]);
	equal(keys(note.from), keys(note.to));
	equal(mode(root + '/var/run/luci-app-kea/taken-back'), 0o600);

	// The next one is an edit again.
	changes.set_service(ctx, 'dhcp6', true);
	equal([ service.taken_back(ctx, 'services'), service.taken_back(ctx, 'dhcp4')?.from ], [ null, from ]);
	changes.set_service(ctx, 'dhcp6', false);
	changes.forget(ctx);
	equal(fs.stat(root + '/var/run/luci-app-kea/taken-back'), null);
	stop('dhcp4');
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
	equal(changes.revert(ctx, [ { name: 'dhcp4', kind: 'off' }, { name: 'dhcp6', kind: 'on' } ]), other, 'one is applied');
	equal(changes.revert(ctx, seen()), { result: true });
	equal([ service.services(ctx).dhcp4.enabled, service.services(ctx).dhcp6.enabled ], [ true, true ]);
	equal(waits(), []);
});

test('a switch that was applied from elsewhere does not hide the next one', () => {
	changes.set_service(ctx, 'dhcp_ddns', false);
	changes.applied(ctx);
	changes.set_service(ctx, 'dhcp_ddns', true);
	start('dhcp_ddns');
	changes.set_service(ctx, 'dhcp_ddns', false);
	equal(waits(), [ 'dhcp_ddns:off' ]);
	stop('dhcp_ddns');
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
