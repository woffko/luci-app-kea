'use strict';

import * as fs from 'fs';
import { test, equal, ok, tmpdir, rm_rf, fixture, done } from './lib.uc';
import * as config from 'luci.kea.config';
import * as importer from 'luci.kea.importer';
import { size as answer_size } from 'luci.kea.answer';
import { parse, stringify } from 'luci.kea.jsonc';

const rich4 = fs.readfile(fixture('kea-dhcp4-rich.conf'));
const rich6 = fs.readfile(fixture('kea-dhcp6-rich.conf'));
const interfaces = [
	{ name: 'lan', device: 'br-lan', ipaddr: '192.168.1.1/24' },
	{ name: 'guest', device: 'br-guest', ipaddr: '192.168.50.1/24' }
];

// A fresh environment: the two rich fixtures and two OpenWrt interfaces.
function env() {
	return { dhcp4: parse(rich4).config, dhcp6: parse(rich6).config, interfaces };
}

function host(name, values) {
	return { '.name': name, ...values };
}

// Classify hosts and index the entries by key.
function classify(hosts, environment) {
	let result = {};

	for (let entry in importer.classify_all(hosts, environment ?? env()))
		result[entry.key] = entry;

	return result;
}

function one(values, environment) {
	return classify([ host('h', values) ], environment);
}

/* ---- one section, two protocols ------------------------------------------ */

test('a dual-stack section yields a DHCPv4 and a DHCPv6 entry', () => {
	let entries = one({
		name: 'laptop',
		mac: [ '02:00:00:00:00:AA' ],
		ip: '192.168.1.77',
		duid: [ '00030001020000000aaa' ],
		hostid: '77'
	});

	equal(sort(keys(entries)), [ 'h:dhcp4', 'h:dhcp6' ]);
	equal(importer.to_public(entries['h:dhcp4']), {
		key: 'h:dhcp4',
		source: 'h',
		family: 'dhcp4',
		status: 'ready',
		selectable: true,
		selected: true,
		disabled: false,
		name: 'laptop',
		identifier_type: 'hw-address',
		identifier: '02:00:00:00:00:aa',
		address: '192.168.1.77',
		subnet: '192.168.1.0/24',
		notes: []
	});
	equal(entries['h:dhcp6'].status, 'ready');
	equal(entries['h:dhcp6'].identifier_type, 'duid');
	equal(entries['h:dhcp6'].identifier, '00:03:00:01:02:00:00:00:0a:aa');
	equal(entries['h:dhcp6'].address, 'fd00:1::77');
	equal(entries['h:dhcp6'].subnet, 'fd00:1::/64');
});

test('a section with only IPv4 or only IPv6 data yields one entry', () => {
	equal(keys(one({ mac: '02:00:00:00:00:aa', ip: '192.168.1.77' })), [ 'h:dhcp4' ]);
	equal(keys(one({ duid: '00030001020000000aaa', hostid: '77' })), [ 'h:dhcp6' ]);
	equal(keys(one({ name: 'empty' })), [ 'h:dhcp4' ]);
	equal(one({ name: 'empty' })['h:dhcp4'].status, 'blocked');
});

test('an IPv6 address in "ip" belongs to the DHCPv6 entry', () => {
	let entries = one({ duid: '00:03:00:01:02:00:00:00:0a:aa', ip: 'FD00:1::EA4D' });

	equal(keys(entries), [ 'h:dhcp6' ]);
	equal(entries['h:dhcp6'].status, 'ready');
	equal(entries['h:dhcp6'].address, 'fd00:1::ea4d');
});

/* ---- DHCPv4 ------------------------------------------------------------- */

function blocked4(values, environment) {
	let entry = one(values, environment)['h:dhcp4'];

	equal(entry.status, 'blocked');
	equal(entry.selectable, false);
	equal(entry.selected, false);

	return entry.notes;
}

test('DHCPv4 entries that cannot become a reservation are blocked with the reason', () => {
	equal(blocked4({ ip: '192.168.1.5' }), [ 'no MAC address' ]);
	equal(blocked4({ name: 'pc', ip: '192.168.1.5' }),
		[ 'no MAC address (dnsmasq matches this host by its name, Kea cannot)' ]);
	equal(blocked4({ mac: '02:00:00:00:00:aa' }), [ 'no IPv4 address' ]);
	equal(blocked4({ mac: '02:00:00:00:00:aa', ip: '192.168.1.300' }), [ 'invalid IPv4 address' ]);
	equal(blocked4({ mac: '02-00-00-00-00-aa', ip: '192.168.1.5' }), [ 'invalid MAC address' ]);
	equal(blocked4({ mac: '02:00:00:00:00:aa', ip: 'ignore' }),
		[ 'dnsmasq ignores this host; a Kea reservation cannot express that' ]);
	equal(blocked4({ mac: [ '02:00:00:00:00:b1', '02:00:00:00:00:b2' ], ip: '192.168.1.90' }),
		[ 'several MAC addresses share one address; Kea reserves an address for one identifier' ]);
});

test('an address outside every Kea subnet is blocked, with a hint when OpenWrt knows the network', () => {
	equal(blocked4({ mac: '02:00:00:00:00:aa', ip: '172.16.9.9' }),
		[ 'the address is outside every Kea DHCPv4 subnet' ]);
	equal(blocked4({ mac: '02:00:00:00:00:aa', ip: '192.168.50.9' }),
		[ 'the address is outside every Kea DHCPv4 subnet; create the subnet for interface guest on the DHCPv4 page first' ]);
});

test('a missing Kea configuration blocks the entries of that protocol only', () => {
	let entries = one({
		mac: '02:00:00:00:00:aa', ip: '192.168.1.77', duid: '00030001020000000aaa', hostid: '77'
	}, { dhcp4: null, dhcp6: parse(rich6).config, interfaces });

	equal(entries['h:dhcp4'].notes, [ 'the Kea DHCPv4 configuration is missing or cannot be parsed' ]);
	equal(entries['h:dhcp6'].status, 'ready');
});

test('dnsmasq settings that Kea cannot express ask for a review', () => {
	let entry = one({
		mac: '02:00:00:00:00:aa',
		ip: '192.168.1.77',
		tag: [ 'special' ],
		match_tag: [ 'known' ],
		networkid: 'lan',
		leasetime: '12h',
		instance: 'main',
		dns: '1',
		broadcast: '1'
	})['h:dhcp4'];

	equal(entry.status, 'review');
	equal(entry.selectable, true);
	equal(entry.selected, false);
	equal(entry.notes, [
		'the dnsmasq tag is not carried over',
		'the dnsmasq tag match is not carried over',
		'the dnsmasq network ID is not carried over',
		'the per-host lease time is not carried over',
		'the dnsmasq instance is not carried over',
		'the hosts file entry (dns) is not carried over',
		'the broadcast flag is not carried over'
	]);
});

test('a disabled static lease can be imported as a disabled reservation', () => {
	let entry = one({ mac: '02:00:00:00:00:aa', ip: '192.168.1.77', enable: '0' })['h:dhcp4'];

	equal(entry.status, 'review');
	equal(entry.disabled, true);
	equal(entry.notes, [ 'the static lease is disabled; it is imported as a disabled reservation' ]);
});

/* ---- what Kea already has ------------------------------------------------ */

test('a reservation Kea already has is reported as present', () => {
	let entry = one({ name: 'nas', mac: '02:00:00:00:00:01', ip: '192.168.1.10' })['h:dhcp4'];

	equal(entry.status, 'present');
	equal(entry.selectable, false);
	equal(entry.notes, [ 'already reserved in Kea' ]);

	/* A lease without a name does not ask to drop the hostname Kea has. */
	equal(one({ mac: '02:00:00:00:00:01', ip: '192.168.1.10' })['h:dhcp4'].status, 'present');
});

test('a different address or hostname for a known client is an update the user must select', () => {
	let moved = one({ name: 'nas', mac: '02:00:00:00:00:01', ip: '192.168.1.20' })['h:dhcp4'];

	equal(moved.status, 'update');
	equal(moved.selectable, true);
	equal(moved.selected, false);
	equal(moved.notes, [ 'Kea reserves 192.168.1.10 for this client; the import changes it to 192.168.1.20' ]);

	let renamed = one({ name: 'storage', mac: '02:00:00:00:00:01', ip: '192.168.1.10' })['h:dhcp4'];

	equal(renamed.status, 'update');
	equal(renamed.notes, [ 'the import sets the hostname of the existing reservation to storage' ]);
});

test('an address reserved for another client is not taken over', () => {
	equal(blocked4({ mac: '02:00:00:00:00:aa', ip: '192.168.1.11' }),
		[ 'the address is already reserved in Kea for 01:02:00:00:00:00:02' ]);
});

test('a client stored as a disabled reservation is not imported again', () => {
	let environment = env();

	environment.dhcp4.Dhcp4.subnet4[0]['user-context']['luci-app-kea'] = {
		'disabled-reservations': [ { 'hw-address': '02:00:00:00:00:AA', 'ip-address': '192.168.1.77' } ]
	};

	let entry = one({ mac: '02:00:00:00:00:aa', ip: '192.168.1.77' }, environment)['h:dhcp4'];

	equal(entry.status, 'present');
	equal(entry.notes, [ 'already stored in Kea as a disabled reservation' ]);
});

/* ---- duplicates ---------------------------------------------------------- */

test('hosts that share a MAC address or an address block each other', () => {
	let entries = classify([
		host('a', { name: 'one', mac: '02:00:00:00:00:aa', ip: '192.168.1.77' }),
		host('b', { name: 'two', mac: '02:00:00:00:00:aa', ip: '192.168.1.78' }),
		host('c', { name: 'three', mac: '02:00:00:00:00:cc', ip: '192.168.1.79' }),
		host('d', { mac: '02:00:00:00:00:dd', ip: '192.168.1.79' }),
		host('e', { name: 'fine', mac: '02:00:00:00:00:ee', ip: '192.168.1.80' })
	]);

	equal(entries['a:dhcp4'].notes, [ 'same MAC address as host two' ]);
	equal(entries['b:dhcp4'].notes, [ 'same MAC address as host one' ]);
	equal(entries['c:dhcp4'].notes, [ 'same address as host d' ]);
	equal(entries['d:dhcp4'].notes, [ 'same address as host three' ]);
	equal(entries['e:dhcp4'].status, 'ready');
});

/* ---- DHCPv6 ------------------------------------------------------------- */

test('DUIDs are read in the OpenWrt notation and normalized', () => {
	equal(importer.parse_duid('00030001020000000AAA'), { duid: '00:03:00:01:02:00:00:00:0a:aa', iaid: '' });
	equal(importer.parse_duid('00:03:00:01:02:00:00:00:0a:aa'), { duid: '00:03:00:01:02:00:00:00:0a:aa', iaid: '' });
	equal(importer.parse_duid('00030001020000000aaa%1f'), { duid: '00:03:00:01:02:00:00:00:0a:aa', iaid: '1f' });

	for (let bad in [ '', '00', '0001', '000', 'zz0102', '00030001%1%2', '*' ])
		equal(importer.parse_duid(bad), null, bad);
});

test('DHCPv6 problems are blocked with the reason', () => {
	let notes = values => one(values)['h:dhcp6'].notes;

	equal(notes({ hostid: '77' }), [ 'no DUID' ]);
	equal(notes({ duid: '00', hostid: '77' }), [ 'invalid or truncated DUID' ]);
	equal(notes({ duid: [ '00030001020000000aaa', '00030001020000000bbb' ], hostid: '77' }),
		[ 'several DUIDs share one address; Kea reserves an address for one identifier' ]);
	equal(notes({ duid: '00030001020000000aaa' }), [ 'no IPv6 token (hostid) or address' ]);
	equal(notes({ duid: '00030001020000000aaa', hostid: 'xyz' }), [ 'invalid IPv6 token' ]);
	equal(notes({ duid: '00030001020000000aaa', ip: 'fd00:9::1' }),
		[ 'the address is outside every Kea DHCPv6 subnet' ]);
});

test('an IAID is dropped with a note', () => {
	let entry = one({ duid: '00030001020000000aaa%1f', hostid: '77' })['h:dhcp6'];

	equal(entry.status, 'review');
	equal(entry.identifier, '00:03:00:01:02:00:00:00:0a:aa');
	equal(entry.notes, [ 'the IAID is not carried over; Kea reserves by DUID only' ]);
});

test('the IPv6 token is placed in the only subnet, or in the one of the host\'s interface', () => {
	let two = env();

	push(two.dhcp6.Dhcp6.subnet6, { id: 9, subnet: 'fd00:50::/64', 'interface': 'br-guest' });

	let lan = one({ mac: '02:00:00:00:00:aa', ip: '192.168.1.77', duid: '00030001020000000aaa', hostid: '77' }, two);
	let guest = one({ mac: '02:00:00:00:00:ab', ip: '192.168.50.9', duid: '00030001020000000aab', hostid: 'ab' }, two);
	let unknown = one({ duid: '00030001020000000aac', hostid: 'ac' }, two);

	equal(lan['h:dhcp6'].address, 'fd00:1::77');
	equal(guest['h:dhcp6'].address, 'fd00:50::ab');
	equal(guest['h:dhcp6'].subnet, 'fd00:50::/64');
	equal(unknown['h:dhcp6'].notes,
		[ 'several Kea DHCPv6 subnets exist; cannot tell which one this host belongs to' ]);

	let none = env();

	none.dhcp6.Dhcp6.subnet6 = [ { id: 1, subnet: 'fd00:1::/80' } ];
	equal(one({ duid: '00030001020000000aaa', hostid: '77' }, none)['h:dhcp6'].notes,
		[ 'no Kea DHCPv6 subnet of /64 or shorter to place the IPv6 token in' ]);
});

test('DHCPv6 reservations Kea already has are recognized by DUID, in either notation', () => {
	let present = one({ name: 'nas', duid: '00030001020000000001', ip: 'fd00:1::10' })['h:dhcp6'];
	let added = one({ name: 'nas', duid: '00030001020000000001', hostid: '99' })['h:dhcp6'];

	equal(present.status, 'present');
	equal(added.status, 'update');
	equal(added.notes, [ 'Kea has a reservation for this client without this address; the import adds it' ]);
});

test('what Kea has for a client is told as it is, and nothing but a string of it', () => {
	let own = env();
	let first = (reservation, name) => {
		own.dhcp4.Dhcp4.subnet4[0].reservations = [ reservation ];

		return one({ name, mac: '02:00:00:00:00:77', ip: '192.168.1.77' }, own)['h:dhcp4'];
	};

	// Kea takes a reservation without an address.
	for (let line in [
		[ { hostname: 'printer' }, 'Kea has a reservation for this client without an address; the import adds it' ],
		[ { 'client-classes': [ 'a' ] }, 'Kea has a reservation for this client without an address; the import adds it' ],
		[ { 'ip-address': '192.168.1.5' }, 'Kea reserves 192.168.1.5 for this client; the import changes it to 192.168.1.77' ],
		[ { 'ip-address': { password: 'topsecret' } }, 'Kea reserves another address for this client; the import changes it to 192.168.1.77' ]
	]) {
		let entry = first({ 'hw-address': '02:00:00:00:00:77', ...line[0] }, 'h');

		equal([ entry.status, entry.notes ], [ 'update', [ line[1] ] ]);
	}

	// The address is taken by somebody whose identifier is no string.
	let taken = first({ 'client-id': { password: 'topsecret' }, 'ip-address': '192.168.1.77' }, 'h');

	equal(length(taken.notes), 1);
	ok(index(taken.notes[0], 'topsecret') < 0, taken.notes[0]);
});

/* ---- commit -------------------------------------------------------------- */

const root = tmpdir();
let accept = { dhcp4: true, dhcp6: true };
let now = 1794415113;

const ctx = config.context({
	root,
	run_dir: root + '/run',
	clock: () => now,
	validator: name => accept[name] ? { valid: true, output: 'ok' } : { valid: false, output: 'Kea says no' }
});

const file4 = config.path(ctx, 'dhcp4');
const file6 = config.path(ctx, 'dhcp6');
const hosts = [
	host('dual', { name: 'laptop', mac: [ '02:00:00:00:00:AA' ], ip: '192.168.1.77', duid: [ '00030001020000000aaa' ], hostid: '77' }),
	host('printer', { name: 'printer', mac: [ '02:00:00:00:00:ab' ], ip: '192.168.1.78', leasetime: '12h' }),
	host('known', { name: 'nas', mac: [ '02:00:00:00:00:01' ], ip: '192.168.1.10' }),
	host('elsewhere', { name: 'far', mac: [ '02:00:00:00:00:c1' ], ip: '172.16.9.9' }),
	host('off', { name: 'spare', mac: [ '02:00:00:00:00:d1' ], ip: '192.168.1.91', enable: '0' })
];

function reset() {
	rm_rf(ctx.conf_dir);
	config.mkdir_p(ctx.conf_dir, 0o755);
	fs.writefile(file4, rich4);
	fs.writefile(file6, rich6);
	accept = { dhcp4: true, dhcp6: true };
}

function statuses() {
	let result = {};

	for (let entry in importer.preview(ctx, hosts, interfaces).entries)
		result[entry.key] = entry.status;

	return result;
}

test('preview reports the state of both files and classifies against them', () => {
	reset();

	let preview = importer.preview(ctx, hosts, interfaces);

	equal(preview.mode, 'dry-run');
	equal(preview.files.dhcp4, { path: file4, exists: true, parsed: true, has_comments: true, error: null });
	equal(statuses(), {
		'dual:dhcp4': 'ready',
		'dual:dhcp6': 'ready',
		'printer:dhcp4': 'review',
		'known:dhcp4': 'present',
		'elsewhere:dhcp4': 'blocked',
		'off:dhcp4': 'review'
	});
	equal(fs.readfile(file4), rich4, 'a preview writes nothing');
});

test('preview copes with a missing and a broken file', () => {
	reset();
	fs.unlink(file6);
	fs.writefile(file4, '{ broken');

	let preview = importer.preview(ctx, hosts, interfaces);

	equal(preview.files.dhcp6.exists, false);
	equal(preview.files.dhcp4.parsed, false);
	ok(preview.files.dhcp4.error, 'the parser error is reported');
	equal(filter(preview.entries, entry => entry.status != 'blocked'), []);
});

test('commit without a selection imports every ready entry into both files', () => {
	reset();

	let result = importer.commit(ctx, hosts, interfaces);

	equal(result, {
		result: true,
		changed: true,
		imported: 2,
		updated: 0,
		skipped: 0,
		skipped_entries: [],
		written: [ 'dhcp4', 'dhcp6' ],
		backups: { dhcp4: '20261111T163833Z', dhcp6: '20261111T163833Z' }
	});

	let before4 = parse(rich4).config;
	let after4 = parse(fs.readfile(file4)).config;

	equal(pop(after4.Dhcp4.subnet4[0].reservations),
		{ 'hw-address': '02:00:00:00:00:aa', 'ip-address': '192.168.1.77', hostname: 'laptop' });
	equal(after4, before4, 'nothing else changed in the DHCPv4 file');

	let before6 = parse(rich6).config;
	let after6 = parse(fs.readfile(file6)).config;

	equal(pop(after6.Dhcp6.subnet6[0].reservations),
		{ duid: '00:03:00:01:02:00:00:00:0a:aa', 'ip-addresses': [ 'fd00:1::77' ], hostname: 'laptop' });
	equal(after6, before6, 'nothing else changed in the DHCPv6 file');

	equal(fs.readfile(file4), stringify(parse(fs.readfile(file4)).config),
		'the file is written in the layout the editors use');
});

test('importing again changes nothing', () => {
	let written4 = fs.readfile(file4);
	let written6 = fs.readfile(file6);

	equal(statuses()['dual:dhcp4'], 'present');
	equal(statuses()['dual:dhcp6'], 'present');

	let result = importer.commit(ctx, hosts, interfaces);

	equal(result.changed, false);
	equal(result.imported, 0);
	equal(result.backups, {});
	equal(fs.readfile(file4), written4);
	equal(fs.readfile(file6), written6);
});

test('commit imports exactly the selected entries and explains what it skipped', () => {
	reset();

	let result = importer.commit(ctx, hosts, interfaces,
		[ 'printer:dhcp4', 'off:dhcp4', 'elsewhere:dhcp4', 'known:dhcp4', 'nobody:dhcp4', 'printer:dhcp4' ]);

	equal(result.imported, 2);
	equal(result.skipped_entries, [
		{ key: 'elsewhere:dhcp4', reason: 'blocked: the address is outside every Kea DHCPv4 subnet' },
		{ key: 'known:dhcp4', reason: 'present: already reserved in Kea' },
		{ key: 'nobody:dhcp4', reason: 'no such entry' }
	]);
	equal(fs.readfile(file6), rich6, 'the DHCPv6 file was not touched');

	let subnet = parse(fs.readfile(file4)).config.Dhcp4.subnet4[0];

	equal(subnet.reservations[3],
		{ 'hw-address': '02:00:00:00:00:ab', 'ip-address': '192.168.1.78', hostname: 'printer' });
	equal(length(subnet.reservations), 4);
	equal(subnet['user-context'], {
		site: 'home',
		'luci-app-kea': {
			'disabled-reservations': [
				{ 'hw-address': '02:00:00:00:00:d1', 'ip-address': '192.168.1.91', hostname: 'spare' }
			]
		}
	});
	equal(statuses()['off:dhcp4'], 'present', 'the disabled reservation is recognized next time');
});

test('a selected update changes the existing reservation in place', () => {
	reset();

	let moved = [ host('known', { name: 'storage', mac: [ '02:00:00:00:00:01' ], ip: '192.168.1.20' }) ];
	let result = importer.commit(ctx, moved, interfaces, [ 'known:dhcp4' ]);

	equal(result.updated, 1);
	equal(result.imported, 0);

	let reservations = parse(fs.readfile(file4)).config.Dhcp4.subnet4[0].reservations;

	equal(reservations[0], { 'hw-address': '02:00:00:00:00:01', 'ip-address': '192.168.1.20', hostname: 'storage' });
	equal(length(reservations), 3);
});

test('each replaced file is backed up', () => {
	reset();
	importer.commit(ctx, hosts, interfaces);
	now += 60;

	let again = [ host('extra', { name: 'extra', mac: [ '02:00:00:00:00:ee' ], ip: '192.168.1.99' }) ];
	let result = importer.commit(ctx, again, interfaces);

	equal(result.backups, { dhcp4: '20261111T163933Z' });
	ok(index(fs.readfile(ctx.backup_dir + '/kea-dhcp4.20261111T163933Z.conf'), '02:00:00:00:00:aa') > 0);
});

test('if Kea rejects one file, neither file is replaced', () => {
	reset();
	accept.dhcp6 = false;

	let result = importer.commit(ctx, hosts, interfaces);

	equal(result, {
		result: false,
		error: 'the imported DHCPv6 configuration failed validation',
		validation: 'Kea says no'
	});
	equal(fs.readfile(file4), rich4);
	equal(fs.readfile(file6), rich6);
	equal(fs.lsdir(ctx.conf_dir), [ 'kea-dhcp4.conf', 'kea-dhcp6.conf' ]);
});

/* ---- leases and reservations ------------------------------------------------ */

function lease_reply() {
	return {
		time: now,
		dhcp4: { items: [
			{ address: '192.168.1.100', hwaddr: '02:00:00:00:00:01' },
			{ address: '192.168.1.101', hwaddr: '02:00:00:00:00:AA' },
			{ address: '192.168.1.10', hwaddr: '02:00:00:00:00:99' },
			{ address: '192.168.1.91', hwaddr: '02:00:00:00:00:d1' },
			{ address: '192.168.1.130', hwaddr: '' }
		] },
		dhcp6: { items: [
			{ address: 'fd00:1::100', duid: '00:03:00:01:02:00:00:00:00:01' },
			{ address: 'fd00:1::200', duid: '00:03:00:01:02:00:00:00:00:77' }
		] }
	};
}

test('a lease is marked when Kea reserves its client or its address', () => {
	reset();

	// The fixture reserves 192.168.1.10 for 02:00:00:00:00:01 ("nas"), and
	// keeps a disabled reservation for 02:00:00:00:00:d1.
	let marked = importer.mark_reserved(ctx, lease_reply());

	equal(map(marked.dhcp4.items, lease => lease.reserved), [ true, false, true, false, false ]);

	let rich = parse(rich6).config.Dhcp6.subnet6[0].reservations[0];

	ok(rich.duid != null, 'the DHCPv6 fixture reserves by DUID');
	equal(map(marked.dhcp6.items, lease => lease.reserved),
		[ lc(replace(rich.duid, ':', '')) == '00030001020000000001', false ]);
});

test('a lease is looked up among the reservations of its own family, however it is written', () => {
	reset();

	let own = config.context({ root: root + '/marks', clock: () => 0 });
	let duid = '00:03:00:01:02:00:00:00:00:0C';

	config.mkdir_p(own.conf_dir, 0o755);
	fs.writefile(config.path(own, 'dhcp4'), sprintf('%J', { Dhcp4: { subnet4: [ { id: 1, subnet: '10.1.0.0/16', reservations: [
		{ 'hw-address': '02:00:00:00:00:0A' }, { 'client-id': '01', 'ip-address': '10.1.0.7' } ] } ] } }));
	fs.writefile(config.path(own, 'dhcp6'), sprintf('%J', { Dhcp6: { subnet6: [ { id: 1, subnet: 'fd00::/64', reservations: [
		{ duid }, { 'hw-address': '02:00:00:00:00:0b', 'ip-addresses': [ 'FD00:0::0007', 'nonsense' ] } ] } ] } }));

	let marked = items => map(items, item => !!item.reserved);
	let four = [ [ '02:00:00:00:00:0a', '10.1.0.1' ], [ '02:00:00:00:00:0b', '10.1.0.7' ], [ '02:00:00:00:00:0b', '10.1.0.70' ], [ '', '10.1.0.2' ], [ null, null ] ];
	let six = [ [ lc(duid), 'fd00::1' ], [ replace(duid, ':', ''), 'fd00::2' ], [ '0001', 'fd00::7' ], [ '0001', 'fd00::8' ], [ '', 'x' ] ];
	let reply = importer.mark_reserved(own, { dhcp4: { items: map(four, one => ({ hwaddr: one[0], address: one[1] })) },
		dhcp6: { items: map(six, one => ({ duid: one[0], address: one[1] })) } });

	equal([ marked(reply.dhcp4.items), marked(reply.dhcp6.items) ],
		[ [ true, true, false, false, false ], [ true, true, true, false, false ] ]);

	// Those of a shared network are reserved as well. Nothing is written there.
	let shared = { name: 'floor' };

	shared.subnet4 = [ { id: 7, subnet: '10.7.0.0/24', reservations: [ { 'hw-address': '02:00:00:00:00:07', 'ip-address': '10.7.0.7' } ] } ];
	shared.subnet6 = [ { id: 7, subnet: 'fd07::/64' } ];
	fs.writefile(config.path(own, 'dhcp4'), sprintf('%J', { Dhcp4: { 'shared-networks': [ shared, 1 ] } }));
	fs.writefile(config.path(own, 'dhcp6'), sprintf('%J', { Dhcp6: { 'shared-networks': [ shared ] } }));
	equal(marked(importer.mark_reserved(own, { dhcp4: { items: [ { hwaddr: '', address: '10.7.0.7' }, { hwaddr: '', address: '10.7.0.8' } ] } }).dhcp4.items), [ true, false ]);
	equal(importer.reserve(own, [], { family: 'dhcp4', identifier: '02:00:00:00:00:08', address: '10.7.0.8' }).error,
		'the subnet 10.7.0.0/24 is in a shared network, where nothing is imported');
	equal(importer.reserve(own, [], { family: 'dhcp6', identifier: duid, address: 'fd07::8' }).error,
		'the subnet fd07::/64 is in a shared network, where nothing is imported');

	// Thousands of both
	let numbers = map(split(sprintf('%2000s', ''), ''), (all, i) => i);
	let mac = n => sprintf('02:00:00:00:%02x:%02x', n / 256, n % 256);

	fs.writefile(config.path(own, 'dhcp4'), sprintf('%J', { Dhcp4: { subnet4: [ { id: 1, subnet: '10.1.0.0/16',
		reservations: map(numbers, n => ({ 'hw-address': mac(n) })) } ] } }));

	let items = map(numbers, n => ({ hwaddr: mac(n + 1000), address: '10.2.0.1' }));
	let from = clock(true);

	equal(length(filter(importer.mark_reserved(own, { dhcp4: { items } }).dhcp4.items, item => item.reserved)), 1000);

	let to = clock(true);

	ok(to[0] - from[0] < 4, sprintf('%d s', to[0] - from[0]));
});

test('reserving a lease writes a reservation the way the import does', () => {
	reset();

	let reply = importer.reserve(ctx, interfaces,
		{ family: 'dhcp4', identifier: '02:00:00:00:00:AA', address: '192.168.1.101', hostname: 'laptop' });

	equal(reply.result, true);
	equal(reply.family, 'dhcp4');
	equal(reply.backups, { dhcp4: '20261111T163933Z' });
	equal(type(reply.warnings), 'array');
	equal(pop(parse(fs.readfile(file4)).config.Dhcp4.subnet4[0].reservations),
		{ 'hw-address': '02:00:00:00:00:aa', 'ip-address': '192.168.1.101', hostname: 'laptop' });
	equal(fs.readfile(file6), rich6, 'the other file is not touched');
	equal(importer.mark_reserved(ctx, lease_reply()).dhcp4.items[1].reserved, true);

	let v6 = importer.reserve(ctx, interfaces,
		{ family: 'dhcp6', identifier: '00:03:00:01:02:00:00:00:00:77', address: 'fd00:1::200', hostname: '' });

	equal(v6.result, true);
	equal(pop(parse(fs.readfile(file6)).config.Dhcp6.subnet6[0].reservations),
		{ duid: '00:03:00:01:02:00:00:00:00:77', 'ip-addresses': [ 'fd00:1::200' ] });
});

// Kea hands a reserved name to the clients and to DNS as it is written, and
// a name taken from a lease may come from anywhere: another server of a
// high availability pair passes on what it is sent.
test('a host name is a name of letters, digits, "-" and "_" joined by dots', () => {
	for (let name in [ 'nas', 'printer-1', 'my_pc', 'host.lan', 'host.lan.', 'a' ])
		equal(importer.valid_hostname(name), true, name);

	for (let name in [ '', '<img src=x onerror=alert(1)>', 'two words', 'a..b', '.lan', 'tab\there', null,
	                   'a' + sprintf('%064d', 0) ])
		equal(importer.valid_hostname(name), false, `${name}`);

	let entries = importer.classify_all([ { '.name': 'bad', name: '"><b>x</b>', mac: '02:00:00:00:00:42', ip: '192.168.1.42' } ], {});

	equal(entries[0].status, 'blocked');
	equal(entries[0].notes[0], 'the hostname is not a valid host name: letters, digits, "-" and "_", joined by dots');
});

test('a lease with a name that is not a host name is not reserved', () => {
	reset();

	let before = fs.readfile(file4);

	equal(importer.reserve(ctx, interfaces,
		{ family: 'dhcp4', identifier: '02:00:00:00:00:AB', address: '192.168.1.102', hostname: '<img src=x onerror=alert(1)>' }),
		{ result: false, error: 'the hostname is not a valid host name: letters, digits, "-" and "_", joined by dots' });
	equal(fs.readfile(file4), before, 'nothing was written');
	equal(importer.reserve(ctx, interfaces,
		{ family: 'dhcp4', identifier: '02:00:00:00:00:AB', address: '192.168.1.102', hostname: '' }).result, true,
		'without a name it is');
});

test('a lease that Kea reserves already, or cannot hold, is refused with the reason', () => {
	reset();

	equal(importer.reserve(ctx, interfaces,
		{ family: 'dhcp4', identifier: '02:00:00:00:00:01', address: '192.168.1.100', hostname: 'nas' }),
		{ result: false, error: 'Kea reserves 192.168.1.10 for this client; the import changes it to 192.168.1.100' });
	equal(importer.reserve(ctx, interfaces,
		{ family: 'dhcp4', identifier: '02:00:00:00:00:99', address: '192.168.1.10', hostname: '' }).error,
		'the address is already reserved in Kea for 02:00:00:00:00:01');
	equal(importer.reserve(ctx, interfaces,
		{ family: 'dhcp4', identifier: '02:00:00:00:00:98', address: '172.16.0.5', hostname: '' }).error,
		'the address is outside every Kea DHCPv4 subnet');
	equal(importer.reserve(ctx, interfaces,
		{ family: 'dhcp4', identifier: 'nonsense', address: '192.168.1.150', hostname: '' }).error,
		'invalid MAC address');
	equal(importer.reserve(ctx, interfaces, { family: 'dhcp5', identifier: 'x', address: 'y' }).error, 'invalid family');
	equal(importer.reserve(ctx, interfaces, { family: 'dhcp4', identifier: null, address: '192.168.1.150' }).error,
		'an identifier and an address are needed');
	equal(importer.reserve(ctx, interfaces,
		{ family: 'dhcp6', identifier: '00:03:00:01:02:00:00:00:00:77', address: '192.168.1.150', hostname: '' }).error,
		'no IPv6 token (hostid) or address', 'an IPv4 address for DHCPv6');
	equal(importer.reserve(ctx, interfaces,
		{ family: 'dhcp4', identifier: '02:00:00:00:00:98', address: 'fd00:1::5', hostname: '' }).error,
		'invalid IPv4 address', 'an IPv6 address for DHCPv4');
	equal(fs.readfile(file4), rich4, 'nothing was written');
	equal(fs.readfile(file6), rich6);
});

/* ---- the import command ---------------------------------------------------- */

test('the command knows its arguments, and no others', () => {
	equal(importer.command_options([]), { dry_run: false, include_review: false, leases: false, leases_file: null, help: false });
	equal(importer.command_options(null), { dry_run: false, include_review: false, leases: false, leases_file: null, help: false });
	equal(importer.command_options([ '--dry-run', '--include-review' ]),
		{ dry_run: true, include_review: true, leases: false, leases_file: null, help: false });
	equal(importer.command_options([ '--leases' ]).leases, true);
	equal(importer.command_options([ '--leases', '--leases-file', '/tmp/saved.leases' ]).leases_file, '/tmp/saved.leases');
	equal(importer.command_options([ '--leases-file', '/tmp/x' ]), { error: '--leases-file is used with --leases' });
	equal(importer.command_options([ '--leases', '--leases-file' ]), { error: 'unknown argument: --leases-file' });
	equal(importer.command_options([ '-h' ]).help, true);
	equal(importer.command_options([ '--help' ]).help, true);
	equal(importer.command_options([ '--dry-run', '--all' ]), { error: 'unknown argument: --all' });
	equal(importer.command_options([ 'commit' ]), { error: 'unknown argument: commit' });
});

const NOTHING_LEFT_TO_WRITE = { result: true, changed: false, imported: 0, updated: 0, skipped: 0, skipped_entries: [], written: [], backups: {} };

function left_keys(reply) {
	return map(reply.left, entry => entry.key + ' ' + entry.status);
}

test('a dry run says what would be imported and what would be left', () => {
	reset();

	let reply = importer.run(ctx, hosts, interfaces, { dry_run: true });

	equal(reply.result, true);
	equal(reply.mode, 'dry-run');
	equal(reply.changed, false);
	equal(reply.selected, [ 'dual:dhcp4', 'dual:dhcp6' ]);
	equal(reply.counts, { ready: 2, review: 2, update: 0, present: 1, blocked: 1 });
	equal(left_keys(reply), [ 'printer:dhcp4 review', 'elsewhere:dhcp4 blocked', 'off:dhcp4 review' ]);
	equal(reply.left[0], {
		key: 'printer:dhcp4', source: 'printer', family: 'dhcp4', status: 'review', name: 'printer',
		identifier: '02:00:00:00:00:ab', address: '192.168.1.78', subnet: '192.168.1.0/24',
		notes: [ 'the per-host lease time is not carried over' ]
	});
	equal(reply.files.dhcp4.has_comments, true);
	equal(fs.readfile(file4), rich4, 'nothing was written');
	equal(fs.readfile(file6), rich6);
});

test('a run imports what is ready and reports what it left, as the files are now', () => {
	reset();

	let reply = importer.run(ctx, hosts, interfaces, {});

	equal(reply.result, true);
	equal(reply.mode, 'commit');
	equal(reply.changed, true);
	equal(reply.imported, 2);
	equal(reply.selected, [ 'dual:dhcp4', 'dual:dhcp6' ]);
	equal(reply.backups, { dhcp4: '20261111T163933Z', dhcp6: '20261111T163933Z' });
	equal(reply.counts, { ready: 0, review: 2, update: 0, present: 3, blocked: 1 });
	equal(left_keys(reply), [ 'printer:dhcp4 review', 'elsewhere:dhcp4 blocked', 'off:dhcp4 review' ]);
	equal(reply.files.dhcp4.has_comments, false, 'the file was written without its comments');
	equal(reply.written, [ 'dhcp4', 'dhcp6' ]);

	reset();
	equal(importer.commit(ctx, hosts, interfaces, [ 'dual:dhcp6' ]).written, [ 'dhcp6' ]);
	reset();
	importer.run(ctx, hosts, interfaces, {});
});

test('a second run writes nothing and leaves the same', () => {
	let written4 = fs.readfile(file4);
	let reply = importer.run(ctx, hosts, interfaces, {});

	equal({ ...reply, mode: null, selected: null, files: null, counts: null, left: null },
		{ ...NOTHING_LEFT_TO_WRITE, mode: null, selected: null, files: null, counts: null, left: null });
	equal(reply.selected, []);
	equal(reply.counts, { ready: 0, review: 2, update: 0, present: 3, blocked: 1 });
	equal(fs.readfile(file4), written4);
});

test('with --include-review the entries that lose a setting are imported too, an update never', () => {
	reset();

	// The static lease of a host Kea already has, with another address.
	let moved = map(hosts, h => h['.name'] == 'known' ?
		host('known', { name: 'storage', mac: [ '02:00:00:00:00:01' ], ip: '192.168.1.20' }) : h);
	let reply = importer.run(ctx, moved, interfaces, { include_review: true });

	equal(reply.result, true);
	equal(reply.imported, 4);
	equal(reply.updated, 0);
	equal(reply.selected, [ 'dual:dhcp4', 'dual:dhcp6', 'printer:dhcp4', 'off:dhcp4' ]);
	equal(left_keys(reply), [ 'known:dhcp4 update', 'elsewhere:dhcp4 blocked' ]);
	equal(parse(fs.readfile(file4)).config.Dhcp4.subnet4[0].reservations[0]['ip-address'], '192.168.1.10',
		'the reservation Kea had is unchanged');
});

test('a refused import writes nothing and says so', () => {
	reset();
	accept.dhcp6 = false;

	let reply = importer.run(ctx, hosts, interfaces, {});

	equal(reply.result, false);
	equal(reply.error, 'the imported DHCPv6 configuration failed validation');
	equal(reply.counts.ready, 2, 'the entries are still ready');
	equal(fs.readfile(file4), rich4);
	equal(fs.readfile(file6), rich6);
});

test('without any Kea DHCP configuration there is nothing to import into', () => {
	reset();
	fs.unlink(file4);
	fs.writefile(file6, '{ broken');

	for (let options in [ {}, { dry_run: true } ]) {
		let reply = importer.run(ctx, hosts, interfaces, options);

		equal(reply.result, false);
		equal(reply.error, 'no Kea DHCP configuration to import into');
		equal(reply.selected, []);
		equal(reply.counts.blocked, 6);
	}

	equal(fs.access(file4), null, 'nothing was written');
});

test('with only one of the two files, the other protocol is left blocked', () => {
	reset();
	fs.unlink(file6);

	let reply = importer.run(ctx, hosts, interfaces, {});

	equal(reply.result, true);
	equal(reply.imported, 1);
	equal(reply.selected, [ 'dual:dhcp4' ]);
	ok('dual:dhcp6 blocked' in left_keys(reply));
	equal(fs.access(file6), null);
});

/* ---- the leases of dnsmasq ---------------------------------------------- */

test('the leases of dnsmasq go to Kea with lease4-add, each once, inside a Kea subnet', () => {
	reset();

	let sent = [];
	let answers = { '192.168.1.120': { result: 1, text: 'lease for address 192.168.1.120 already exists' } };
	let lctx = config.context({
		root, run_dir: root + '/run', clock: () => now,
		control: (name, command) => {
			if (command == 'status-get')
				return { result: 0, arguments: {} };

			push(sent, command);

			return answers[command.arguments['ip-address']] ?? { result: 0, text: 'Lease for address added.' };
		}
	});
	const leases = join('\n', [
		sprintf('%d 02:00:00:00:00:AA 192.168.1.101 laptop 01:02:00:00:00:00:aa', now + 600),
		sprintf('%d 02:00:00:00:00:bb 192.168.1.120 * *', now + 300),
		sprintf('%d 02:00:00:00:00:cc 192.168.1.130 gone *', now - 5),
		sprintf('%d 02:00:00:00:00:dd 172.16.9.9 far *', now + 300),
		'0 02:00:00:00:00:ee 192.168.1.140 forever *',
		'',
		'duid 00:01:00:01:aa:bb:cc:dd'
	]);

	let reply = importer.move_leases(lctx, leases, now);

	equal(reply.result, true);
	equal(reply.added, 1);
	equal(sent[0], { command: 'lease4-add', arguments: {
		'ip-address': '192.168.1.101', 'hw-address': '02:00:00:00:00:aa', 'subnet-id': 3,
		'valid-lft': 600, expire: now + 600, hostname: 'laptop', 'client-id': '01:02:00:00:00:00:aa'
	} });
	equal(sent[1].arguments.hostname, null, 'no name for "*"');
	equal(reply.skipped, [
		{ address: '192.168.1.120', reason: 'lease for address 192.168.1.120 already exists' },
		{ address: '192.168.1.130', reason: 'the lease has run out' },
		{ address: '172.16.9.9', reason: 'the address is in no DHCPv4 subnet of Kea' },
		{ address: '192.168.1.140', reason: 'the lease has no end; Kea is given none such' }
	]);
});

test('a name in the lease file of dnsmasq that is not a host name is left out', () => {
	reset();

	let sent = [];
	let lctx = config.context({
		root, run_dir: root + '/run', clock: () => now,
		control: (name, command) => {
			if (command != 'status-get')
				push(sent, command);

			return { result: 0, arguments: {} };
		}
	});

	equal(importer.move_leases(lctx, sprintf('%d 02:00:00:00:00:AA 192.168.1.101 <b>x</b> *', now + 600), now).added, 1);
	equal(sent[0].arguments.hostname, null);
});

test('the lease file of dnsmasq is read only when it is a plain file of a sensible size', () => {
	let leases = root + '/dhcp.leases';

	equal(importer.read_lease_file(root + '/none'), { content: null });
	fs.writefile(leases, '1 02:00:00:00:00:aa 192.168.1.101 laptop *\n');
	equal(importer.read_lease_file(leases), { content: '1 02:00:00:00:00:aa 192.168.1.101 laptop *\n' });
	equal(importer.read_lease_file(root), { error: root + ' is not a plain file' });
	fs.symlink(leases, root + '/linked.leases');
	equal(importer.read_lease_file(root + '/linked.leases'), { error: root + '/linked.leases is not a plain file' }, 'nor a link');
	fs.unlink(root + '/linked.leases');

	let big = fs.open(leases, 'w');

	big.seek(4 * 1024 * 1024);
	big.write('x');
	big.close();
	equal(importer.read_lease_file(leases), { error: leases + ' is larger than 4194304 bytes' });
	fs.unlink(leases);
});

test('without a running Kea, or without its lease commands, no lease moves', () => {
	let down = config.context({ root, run_dir: root + '/run', control: () => ({ error: 'connect-failed' }) });

	equal(importer.move_leases(down, '1 02:00:00:00:00:aa 192.168.1.101 x *', 0),
		{ result: false, reason: 'kea-not-running', added: 0, skipped: [] });

	let bare = config.context({ root, run_dir: root + '/run',
		control: (name, command) => command == 'status-get' ? { result: 0 } : { result: 2, text: "'lease4-add' command not supported." } });

	equal(importer.move_leases(bare, sprintf('%d 02:00:00:00:00:aa 192.168.1.101 x *', now + 60), now).reason,
		'the lease commands hook of Kea is not loaded');
});

// The work is done when the answer is made. One that is too large for ubus would not be
// sent, and the page would tell of a move or an import that failed.
test('of thousands that were not taken the first ones are listed, and the others are counted', () => {
	let lctx = config.context({ root, run_dir: root + '/run', clock: () => now, control: (name, command) =>
		command == 'status-get' || command.arguments['ip-address'] == '192.168.1.101' ? { result: 0, arguments: {} } : { result: 1, text: 'refused' } });
	let reply, told;

	// They have run out, are in no subnet, or are refused by Kea.
	for (let line in [ [ now - 5, '192.168.1.130' ], [ now + 60, '203.0.113.9' ], [ now + 60, '192.168.1.131' ] ]) {
		reply = importer.move_leases(lctx, join('\n', [ sprintf('%d 02:00:00:00:00:aa 192.168.1.101 laptop *', now + 60),
			...map(split(sprintf('%8000s', ''), ''), () => sprintf('%d 02:00:00:00:00:cc %s gone *', ...line)) ]), now);
		told = importer.with_first_skipped(reply);

		equal([ told.result, told.added, length(told.skipped), told.more ], [ true, 1, 200, 7800 ]);
		equal(told.skipped[199], reply.skipped[199]);
		ok(answer_size(told) < 100 * 1024);

		// Who runs the command counts them itself.
		equal([ length(reply.skipped), 'more' in reply ], [ 8000, false ]);
	}

	equal(importer.with_first_skipped({ result: true, skipped: [ 1 ] }), { result: true, skipped: [ 1 ] });

	reset();

	let keys = map(split(sprintf('%5000s', ''), ''), (all, i) => `gone${i}:dhcp4`);

	reply = importer.with_first_skipped(importer.commit(ctx, hosts, interfaces, [ ...keys, 'printer:dhcp4' ]));
	equal([ reply.result, reply.imported, reply.skipped, length(reply.skipped_entries), reply.more ], [ true, 1, 5000, 200, 4800 ]);
});

test('a note names a few of the hosts with the same address, and counts the others', () => {
	reset();

	let same = map(split(sprintf('%400s', ''), ''), (all, i) => ({ '.name': `h${i}`, name: `h${i}`,
		mac: sprintf('02:00:00:01:%02x:%02x', i / 256, i % 256), ip: '192.168.1.99' }));
	let entries = importer.preview(ctx, same, interfaces).entries;

	equal(entries[0].notes, [ 'same address as host h1, h2, h3, h4, h5 and 394 more' ]);
	equal(entries[3].notes, [ 'same address as host h0, h1, h2, h4, h5 and 394 more' ]);
	equal(importer.preview(ctx, slice(same, 0, 6), interfaces).entries[0].notes, [ 'same address as host h1, h2, h3, h4, h5' ]);
});

test('an import that failed at its second file says which one is written', () => {
	reset();

	// Kea takes both files at first, and refuses the DHCPv6 one when it is saved.
	let looks = {};
	let picky = config.context({ root, clock: ctx.clock, validator: (name, file) => {
		looks[name] = (looks[name] ?? 0) + 1;

		return name == 'dhcp6' && looks[name] > 1 ? { valid: false, output: 'no more' } : { valid: true, output: '' };
	} });
	let ready = map(filter(importer.preview(picky, hosts, interfaces).entries, entry => entry.status == 'ready'), entry => entry.key);
	let reply = importer.commit(picky, hosts, interfaces, ready);

	equal([ reply.result, reply.changed, reply.validation, reply.written, keys(reply.backups) ], [ false, true, 'no more', [ 'dhcp4' ], [ 'dhcp4' ] ]);
	ok(fs.readfile(file4) != rich4 && fs.readfile(file6) == rich6);
	reset();
});

test('of more entries than an answer takes those that can be imported are told first', () => {
	let states = [ 'present', 'blocked', 'review', 'update', 'ready' ];
	let long = sprintf('%1000s', '');
	let entries = n => map(split(sprintf('%' + n + 's', ''), ''), (all, i) => ({ key: `${i}`, status: states[i % 5], name: long }));
	let count = (list, status) => length(filter(list, entry => entry.status == status));

	let short = importer.shortened({ mode: 'dry-run', entries: entries(500) });

	equal([ short.mode, length(short.entries), short.more ], [ 'dry-run', 500, 0 ]);

	let cut = importer.shortened({ entries: entries(2000) });

	equal([ count(cut.entries, 'ready'), count(cut.entries, 'update'), count(cut.entries, 'present') ], [ 400, 400, 0 ]);
	ok(count(cut.entries, 'review') > 50 && count(cut.entries, 'review') < 200 && count(cut.entries, 'blocked') == 0);
	equal(length(cut.entries) + cut.more, 2000);
	equal(map(slice(cut.entries, 0, 4), entry => entry.key), [ '2', '3', '4', '7' ], 'in the order of before');
});

rm_rf(root);
done();
