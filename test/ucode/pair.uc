'use strict';

import { test, equal, ok, done } from './lib.uc';
import * as pair from 'luci.kea.pair';

// The pure part of the pair: what is shared of a file, what stays with the
// node, how two states become one and what a state says.

const HA = '/usr/lib/kea/hooks/libdhcp_ha.so';

function file(name, address, extra) {
	return sprintf('%J', {
		Dhcp4: {
			'interfaces-config': { interfaces: [ 'br-lan/' + address ] },
			'hooks-libraries': [
				{ library: '/usr/lib/kea/hooks/libdhcp_lease_cmds.so' },
				{ library: HA, parameters: { 'high-availability': [ {
					'this-server-name': name,
					mode: 'hot-standby',
					peers: extra?.peers ?? [
						{ name: 'one', url: 'http://10.0.0.1:8001/', role: 'primary' },
						{ name: 'two', url: 'http://10.0.0.2:8001/', role: 'standby' }
					]
				} ] } }
			],
			subnet4: extra?.subnet4 ?? [ { id: 1, subnet: '10.0.0.0/24' } ]
		}
	});
}

const own = (name, address) => ({ name, addresses: [
	{ device: 'br-lan', address, prefix: 24 },
	{ device: 'br-lan', address: 'fe80::' + substr(address, 7), prefix: 64 },
	{ device: 'eth9', address: '192.168.9.' + substr(address, 7), prefix: 24 }
] });

const one = own('one', '10.0.0.1');
const two = own('two', '10.0.0.2');

function shared(content, node) {
	let part = pair.share('dhcp4', content, node);

	ok(part.config, 'shared: ' + (part.code ?? ''));

	return part.config;
}

const marked = config => config.Dhcp4['interfaces-config'].interfaces;
const relation = config => config.Dhcp4['hooks-libraries'][1].parameters['high-availability'][0];

test('two nodes that differ in name and address have the same shared part', () => {
	let a = shared(file('one', '10.0.0.1'), one);
	let b = shared(file('two', '10.0.0.2', { peers: [
		{ name: 'two', role: 'standby', url: 'http://10.0.0.2:8001/' },
		{ name: 'one', url: 'http://10.0.0.1:8001/', role: 'primary' }
	] }), two);

	equal(marked(a), [ 'br-lan/@10.0.0.0/24' ]);
	equal(relation(a)['this-server-name'], '@this-node');
	equal(pair.comparable('dhcp4', a), pair.comparable('dhcp4', b));
});

test('a node puts its own name and address in', () => {
	let made = pair.adopt('dhcp4', shared(file('one', '10.0.0.1'), one), two, null);

	equal(marked(made.config), [ 'br-lan/10.0.0.2' ]);
	equal(relation(made.config)['this-server-name'], 'two');
	equal(made.config, json(file('two', '10.0.0.2')));
});

test('sharing and adopting on the same node gives the file back', () => {
	let content = file('one', '10.0.0.1');

	equal(pair.adopt('dhcp4', shared(content, one), one, null).config, json(content));
});

test('a node without a file of its own finds its name by its address', () => {
	let made = pair.adopt('dhcp4', shared(file('one', '10.0.0.1'), one), { ...two, name: '' }, null);

	equal(relation(made.config)['this-server-name'], 'two');
});

test('a node that is no peer is refused, not given a name', () => {
	let made = pair.adopt('dhcp4', shared(file('one', '10.0.0.1'), one), own('three', '10.0.0.3'), null);

	equal(made, { code: 'not-a-peer', detail: 'one, two' });
});

test('a node without an address in the network is refused', () => {
	let node = { name: 'two', addresses: [ { device: 'br-lan', address: '10.9.0.2', prefix: 24 } ] };

	equal(pair.adopt('dhcp4', shared(file('one', '10.0.0.1'), one), node, null),
		{ code: 'no-address', detail: 'br-lan 10.0.0.0/24' });
});

test('of two addresses in the network the one in use is kept', () => {
	let node = { name: 'two', addresses: [
		{ device: 'br-lan', address: '10.0.0.9', prefix: 24 }, { device: 'br-lan', address: '10.0.0.2', prefix: 24 }
	] };
	let common = shared(file('one', '10.0.0.1'), one);

	equal(marked(pair.adopt('dhcp4', common, node, json(file('two', '10.0.0.2'))).config), [ 'br-lan/10.0.0.2' ]);
	equal(pair.adopt('dhcp4', common, node, null).code, 'ambiguous-address');
});

test('an address that is not the node\'s own stays as it is', () => {
	equal(marked(shared(file('one', '10.0.0.5'), one)), [ 'br-lan/10.0.0.5' ]);
	equal(marked(shared(file('one', '192.168.9.1'), one)), [ 'br-lan/192.168.9.1' ]);
});

test('two own addresses of one network cannot be shared', () => {
	let config = json(file('one', '10.0.0.1'));
	let node = { name: 'one', addresses: [ ...one.addresses, { device: 'br-lan', address: '10.0.0.7', prefix: 24 } ] };

	push(config.Dhcp4['interfaces-config'].interfaces, 'br-lan/10.0.0.7');
	equal(pair.share('dhcp4', sprintf('%J', config), node), { code: 'two-addresses', detail: 'br-lan/@10.0.0.0/24' });
});

test('DHCPv6: link-local addresses and IPv6 peer URLs', () => {
	let content = sprintf('%J', { Dhcp6: {
		'interfaces-config': { interfaces: [ 'br-lan/fe80:0::1', 'br-lan' ] },
		'hooks-libraries': [ { library: HA, parameters: { 'high-availability': [ {
			'this-server-name': 'one',
			peers: [ { name: 'one', url: 'http://[fe80::1]:8002/' }, { name: 'two', url: 'http://[fe80::2]:8002/' } ]
		} ] } } ]
	} });
	let part = pair.share('dhcp6', content, one);

	equal(part.config.Dhcp6['interfaces-config'].interfaces, [ 'br-lan/@fe80::/64', 'br-lan' ]);

	let made = pair.adopt('dhcp6', part.config, { ...two, name: '' }, null).config.Dhcp6;

	equal(made['interfaces-config'].interfaces, [ 'br-lan/fe80::2', 'br-lan' ]);
	equal(made['hooks-libraries'][0].parameters['high-availability'][0]['this-server-name'], 'two');
});

test('own addresses of the other daemons', () => {
	let agent = pair.share('ctrl_agent', '{ "Control-agent": { "http-host": "10.0.0.1", "http-port": 8000 } }', one);

	equal(agent.config['Control-agent']['http-host'], '@10.0.0.0/24');
	equal(pair.adopt('ctrl_agent', agent.config, two, null).config['Control-agent']['http-host'], '10.0.0.2');

	let ddns = pair.share('dhcp_ddns', '{ "DhcpDdns": { "ip-address": "127.0.0.1" } }', one);

	equal(ddns.config.DhcpDdns['ip-address'], '127.0.0.1');
});

test('files that cannot be shared say why', () => {
	equal(pair.share('dhcp4', '{ "Dhcp4": { "subnet4": [ <?include "/etc/kea/s.json"?> ] } }', one), { code: 'include' });
	equal(pair.share('dhcp4', '{ "Dhcp4": ', one).code, 'unreadable');
	equal(pair.share('dhcp4', '{ "Dhcp6": {} }', one).code, 'unreadable');
	equal(pair.share('dhcp4', replace(file('one', '10.0.0.1'), '"this-server-name": "one", ', ''), one).code, 'no-name');
	ok(pair.share('dhcp4', '{ // a <comment>\n "Dhcp4": { "a": "<x>" } }', one).config, 'only a directive counts');
});

test('the order of keys does not make a difference, that of pools does', () => {
	let compare = value => pair.comparable('dhcp4', { Dhcp4: value });

	equal(compare({ a: 1, b: { c: 1, d: [ 1 ] } }), compare({ b: { d: [ 1 ], c: 1 }, a: 1 }));
	ok(compare({ a: [ 1, 2 ] }) != compare({ a: [ 2, 1 ] }));
});

// ---- versions and merging ---------------------------------------------------

const body = '{"Dhcp4": {}}';

test('a version is later than the one it was made from, whatever the clock says', () => {
	let first = pair.successor(null, 'one', 1000, 'aa', body);
	let second = pair.successor(first, 'two', 10, 'bb', body);

	equal(second.time, 1000);
	equal(second.history, [ '1000-aa' ]);
	equal(pair.later(first, second), second);
	equal(pair.later(second, first), second);
	ok(pair.follows(second, '1000-aa') && !pair.follows(first, second.version));
});

test('of two versions made from one of a time to come, that of the later edit counts', () => {
	let edited = (known, author, time, random) => pair.successor(known, author, time, random, body);

	for (let start in [ 'ffffffff', '00000000', '9' ]) {
		let known = edited(null, 'one', 90000, start);
		let left = edited(known, 'one', 1000, 'ffffffff');
		let right = edited(known, 'two', 1001, '00000000');

		equal([ left.time, right.time ], [ 90000, 90000 ], 'the time does not go on into the future');
		equal([ pair.edited_at(known), pair.edited_at(left), pair.edited_at(right) ], [ 90000, 1000, 1001 ]);
		equal([ pair.later(left, right), pair.later(right, left) ], [ right, right ]);
		equal([ pair.later(known, left), pair.later(right, known) ], [ left, right ]);

		// One more on the first node, which is later than both
		let third = edited(left, 'one', 1002, '00000000');

		equal([ third.time, pair.edited_at(third) ], [ 90000, 1002 ]);
		equal([ pair.later(third, right), pair.later(left, third) ], [ third, third ]);

		// Of the same second, and with a clock that was set back
		for (let time in [ 1002, 3 ]) {
			let next = edited(third, 'one', time, '00000000');

			equal([ pair.later(third, next), pair.edited_at(next) ], [ next, time ]);
		}

		let same = edited(edited(null, 'one', 1000, 'ffffffff'), 'one', 1000, '00000000');

		equal([ same.time, pair.later(edited(null, 'one', 1000, 'ffffffff'), same) ], [ 1000, same ], 'in one second');

		// With the clock past it all is as ever.
		let after = edited(third, 'two', 90001, '00000000');

		equal([ after.time, after.version ], [ 90001, '90001-00000000' ]);
		equal(pair.later(after, third), after);

		// A partner of 0.17.3 makes one of the next second.
		equal(pair.later(third, { ...third, version: '90001-00000000', time: 90001 }).time, 90001);
	}
});

// A clock that was ahead by a day, then by an hour, and is right again
test('of two later edits the later one counts also after a clock was ahead twice', () => {
	let edited = (known, author, time, random) => pair.successor(known, author, time, random, body);

	for (let random in [ 'ffffffff', '00000000' ]) {
		let day = edited(null, 'one', 90000, 'ffffffff');
		let hour = edited(day, 'one', 4600, 'ffffffff');
		let left = edited(hour, 'one', 1000, 'ffffffff');
		let right = edited(hour, 'two', 1001, random);

		equal([ pair.edited_at(left), pair.edited_at(right) ], [ 1000, 1001 ]);
		equal([ pair.later(left, right), pair.later(right, left), pair.later(hour, left) ], [ right, right, left ]);

		// One node was still ahead: its edit is behind the other one by its clock.
		let ahead = edited(hour, 'two', 4700, random);

		equal([ pair.later(left, ahead), pair.edited_at(ahead) ], [ ahead, 4700 ]);
		equal(pair.later(ahead, edited(ahead, 'one', 1002, random)).time, 90000);
	}
});

test('every version is later than the one before, whatever the clocks do, and none grows without end', () => {
	let item = null;
	let at = 100000;

	for (let i = 0; i < 400; i++) {
		at = [ at, at - 1, at - 5000, at + 1, at + 700, 1000 - i, 50000 ][i * 7 % 11 % 7];

		let next = pair.successor(item, 'one', max(at, 1), (i % 2) ? '00000000' : 'ffffffff', body);

		equal(pair.later(item, next), next, next.version);
		equal(pair.later(next, item), next, next.version);
		ok(length(next.version) < 100, next.version);
		item = next;
	}
});

test('the history of an item does not grow without end', () => {
	let item = null;

	for (let i = 0; i < 100; i++)
		item = pair.successor(item, 'one', i, 'a', body);

	equal(length(item.history), 64);
	equal(item.history[0], '98-a');
});

function state(fields) {
	return { ...pair.empty(), enabled: true, changed: 1, ...fields };
}

test('merging gives the same result in every order', () => {
	let base = pair.successor(null, 'one', 100, 'aa', body);
	let left = state({ items: { dhcp4: pair.successor(base, 'one', 200, 'bb', body) }, seen: 4,
		nodes: { one: { name: 'one', label: 'l', seq: 3, items: {}, lost: [] } } });
	let right = state({ items: { dhcp4: pair.successor(base, 'two', 200, 'cc', body), dhcp6: base }, changed: 9, enabled: false,
		nodes: { one: { name: 'one', label: 'l', seq: 2, items: {}, lost: [] }, two: { name: 'two', label: 'm', seq: 1, items: {}, lost: [] } } });
	let third = state({ items: { dhcp6: pair.successor(base, 'two', 300, 'dd', body) }, changed: 5 });
	let all = pair.merge(pair.merge(left, right), third);

	equal(all.items.dhcp4.version, '200-cc');
	equal(all.items.dhcp6.version, '300-dd');
	equal(all.enabled, false);
	equal(all.seen, 4);
	equal(all.nodes.one.seq, 3);
	equal(pair.merge(third, pair.merge(right, left)), all);
	equal(pair.merge(pair.merge(third, left), right), all);
	equal(pair.merge(all, left), all);
});

// ---- what a state says --------------------------------------------------------

function running(version, extra) {
	return { version, state: 'runs', ...(extra ?? {}) };
}

function pair_state(fields) {
	let part = shared(file('one', '10.0.0.1'), one);
	let item = pair.successor(null, 'one', 1000, 'aa', sprintf('%J', part));
	let result = state({ items: { dhcp4: item } });

	pair.speak(result, 'one', 'node1', { dhcp4: fields?.one ?? running(item.version) }, []);

	if (fields?.two !== false)
		pair.speak(result, 'two', 'node2', { dhcp4: fields?.two ?? running(item.version) }, fields?.lost);

	return result;
}

const codes = found => map(found.problems, problem => problem.node + ':' + problem.code + ':' + problem.level);

test('both nodes run the same version: nothing to tell', () => {
	equal(pair.verdict(pair_state(), 5000), { level: 'ok', problems: [], lost: [] });
	equal(pair.members(pair_state()), [ 'one', 'two' ]);
});

test('a change under way is waited for, and is a fault when it does not arrive', () => {
	let waiting = pair_state({ two: running('900-zz') });

	equal(codes(pair.verdict(waiting, 1050)), [ 'two:behind:wait' ]);
	equal(codes(pair.verdict(waiting, 1200)), [ 'two:behind:bad' ]);
	equal(codes(pair.verdict(pair_state({ two: false }), 1200)), [ 'two:silent:bad' ]);
	equal(codes(pair.verdict(pair_state({ two: { version: '1000-aa', state: 'waits', code: 'partner-away' } }), 1050)),
		[ 'two:partner-away:wait' ]);
});

test('a refusal is a fault at once and carries its reason', () => {
	let found = pair.verdict(pair_state({ two: { version: '1000-aa', state: 'refused', code: 'invalid', detail: 'no such hook' } }), 1001);

	equal(found.level, 'bad');
	equal(found.problems, [ { node: 'two', item: 'dhcp4', code: 'invalid', detail: 'no such hook', level: 'bad' } ]);
});

test('a refusal of an older version is not a refusal of this one', () => {
	equal(codes(pair.verdict(pair_state({ two: { version: '900-zz', state: 'refused', code: 'invalid' } }), 1001)), [ 'two:behind:wait' ]);
});

test('a change saved and not applied is told once and is not a fault', () => {
	let found = pair.verdict(pair_state({ one: { version: '1000-aa', state: 'written' },
		two: { version: '1000-aa', state: 'waits', code: 'author' } }), 9000);

	equal(codes(found), [ 'one:not-applied:wait' ]);
});

test('a daemon that is switched off is not a difference', () => {
	equal(pair.verdict(pair_state({ one: { version: '1000-aa', state: 'off' }, two: { version: '1000-aa', state: 'off' } }), 9000).level, 'ok');
});

test('a replaced edit is told until it was read', () => {
	let value = pair_state({ lost: [ { item: 'dhcp4', time: 990, by: 'one', backup: 'x', at: 1010 } ] });

	equal(pair.verdict(value, 1020).lost, [ { node: 'two', item: 'dhcp4', time: 990, by: 'one', backup: 'x', at: 1010 } ]);
	value.seen = 1010;
	equal(pair.verdict(value, 1020).lost, []);
});

test('a node speaks up only when it has something new to say', () => {
	let value = pair_state();

	equal(pair.speak(value, 'one', 'node1', { dhcp4: running('1000-aa') }, []), false);
	equal(value.nodes.one.seq, 1);
	equal(pair.speak(value, 'one', 'node1', { dhcp4: running('1001-aa') }, []), true);
	equal(value.nodes.one.seq, 2);
});

test('a file of a later release or of something else is told apart', () => {
	equal(pair.decode([ { '.type': 'pair', '.name': 'pair', format: '2' } ]), { code: 'newer' });
	equal(pair.decode([]), { code: 'damaged' });
	equal(pair.decode([ { '.type': 'pair', '.name': 'pair', format: '1' },
		{ '.type': 'item', '.name': 'dhcp4', version: 'x', content: '{ "Dhcp' } ]), { code: 'damaged' });
});

// ---- cases of the external review of 0.17.0 ------------------------------------------

test('a node with another mask does not take the address for its own', () => {
	equal(pair.adopt('dhcp4', shared(file('one', '10.0.0.1'), one), { name: 'two', addresses: [ { device: 'br-lan', address: '10.0.0.2', prefix: 23 } ] }, null),
		{ code: 'other-mask', detail: '10.0.0.2/23, br-lan 10.0.0.0/24' });
});

test('a peer URL may be written in capitals and with a zone', () => {
	for (let url in [ 'HTTP://10.0.0.2:8001/', 'http://[fe80::2%br-lan]:8001/' ]) {
		let file = { Dhcp4: { 'hooks-libraries': [ { library: 'libdhcp_ha.so', parameters: { 'high-availability': [ {
			'this-server-name': 'one', peers: [ { name: 'one', url: 'http://10.0.0.1:8001/' }, { name: 'two', url } ] } ] } } ] } };
		let node = { name: '', addresses: [ { device: 'br-lan', address: '10.0.0.2', prefix: 24 },
			{ device: 'br-lan', address: 'fe80::2', prefix: 64 } ] };

		equal(pair.name_here('dhcp4', file, node), 'two', url);
		equal(pair.misnamed('dhcp4', file, node), 'two', url);
	}
});

test('a single control socket has an address of the node as well', () => {
	let content = sprintf('%J', { 'Control-agent': { 'control-socket': { 'socket-type': 'http', 'socket-address': '10.0.0.1' } } });
	let part = pair.share('ctrl_agent', content, one).config;

	equal(part['Control-agent']['control-socket']['socket-address'], '@10.0.0.0/24');
	equal(pair.adopt('ctrl_agent', part, two, null).config['Control-agent']['control-socket']['socket-address'], '10.0.0.2');
});

test('two words of a node with one number merge the same whether they come from a file or not', () => {
	let word = items => ({ ...pair.empty(), nodes: { one: { name: 'one', label: 'x', seq: 1, items, lost: [], since: 0, left: false } } });
	let here = word({ dhcp4: { version: '1-a', state: 'runs' } });
	let there = word({ dhcp4: { state: 'written', version: '1-a' } });

	equal(pair.merge(here, there).nodes.one.items.dhcp4.state, pair.merge(there, here).nodes.one.items.dhcp4.state);
});

test('the peers may have other names for DHCPv6', () => {
	let ha = (root, one, two) => ({ [root]: { 'hooks-libraries': [ { library: 'libdhcp_ha.so', parameters: { 'high-availability': [
		{ peers: [ { name: one }, { name: two } ] } ] } } ] } });
	let state = { ...pair.empty(), enabled: true, changed: 1000, items: {
		dhcp4: { version: '1-a', time: 1000, author: 'one', history: [], content: sprintf('%J', ha('Dhcp4', 'one', 'two')) },
		dhcp6: { version: '1-b', time: 1000, author: 'one', history: [], content: sprintf('%J', ha('Dhcp6', 'v6-one', 'v6-two')) } } };

	equal(pair.members(state), [ 'one', 'two' ]);

	for (let name in [ 'one', 'two' ])
		pair.speak(state, name, name, { dhcp4: { version: '1-a', state: 'runs' }, dhcp6: { version: '1-b', state: 'runs' } }, []);

	equal(pair.verdict(state, 9000).level, 'ok');
});

test('a pair without a configuration is never well', () => {
	let state = { ...pair.empty(), enabled: true, changed: 1000 };

	pair.speak(state, 'one', 'node1', { dhcp4: { version: '', state: 'blocked', code: 'include' } }, []);

	let found = pair.verdict(state, 1001);

	equal([ found.level, found.problems[0].node, found.problems[0].code ], [ 'bad', 'one', 'include' ]);
});

test('numbers and lists of a damaged file have their limits', () => {
	let head = { '.type': 'pair', format: '1', enabled: '1', changed: '999999999999999', seen: '0' };
	let history = [];

	for (let i = 0; i < 500; i++)
		push(history, `${i}-x`);

	let read = pair.decode([ head, { '.type': 'item', '.name': 'dhcp4', version: '1-a', time: '1', author: 'one', history, content: '{}' } ]);

	equal(read.state.changed, 0);
	equal(length(read.state.items.dhcp4.history), 64);

	// What a node says was replaced may be any number of entries
	let lost = map(history, name => ({ item: 'dhcp4', at: 1, by: name }));

	read = pair.decode([ head, { '.type': 'node', '.name': 'n', name: 'one', seq: '1', state: sprintf('%J', { lost }) } ]);
	equal(length(read.state.nodes.one.lost), pair.LOST_MAX);
});

test('relations_text ignores peer order and timer changes, detects endpoint changes', () => {
	let make = (peers, hb) => ({ Dhcp4: { 'hooks-libraries': [ { library: 'libdhcp_ha.so', parameters: {
		'high-availability': [ { 'this-server-name': 'one', mode: 'hot-standby', 'heartbeat-delay': hb, peers } ]
	} } ] } });
	let a = make([ { name: 'one', url: 'http://10.0.0.1:8001/', role: 'primary' }, { name: 'two', url: 'http://10.0.0.2:8001/', role: 'standby' } ], 3000);
	let b = make([ { role: 'standby', url: 'http://10.0.0.2:8001/', name: 'two' }, { role: 'primary', url: 'http://10.0.0.1:8001/', name: 'one' } ], 9000);
	let c = make([ { name: 'one', url: 'http://10.0.0.1:8005/', role: 'primary' }, { name: 'two', url: 'http://10.0.0.2:8005/', role: 'standby' } ], 3000);

	equal(pair.relations_text('dhcp4', a), pair.relations_text('dhcp4', b));
	ok(pair.relations_text('dhcp4', a) != pair.relations_text('dhcp4', c));
});

test('absent dhcp4 on one node while running on the other is a fault', () => {
	let ha = { Dhcp4: { 'hooks-libraries': [ { library: 'libdhcp_ha.so', parameters: { 'high-availability': [
		{ peers: [ { name: 'one' }, { name: 'two' } ] } ] } } ] } };
	let state = { ...pair.empty(), enabled: true, changed: 1000, items: {
		dhcp4: { version: '1-a', time: 1000, author: 'one', history: [], content: sprintf('%J', ha) } } };

	pair.speak(state, 'one', 'node1', { dhcp4: { version: '1-a', state: 'runs' } }, []);
	pair.speak(state, 'two', 'node2', { dhcp4: { version: '1-a', state: 'absent' } }, []);

	let found = pair.verdict(state, 1005);

	equal([ found.level, found.problems[0].node, found.problems[0].code, found.problems[0].detail ],
		[ 'bad', 'two', 'not-installed', 'kea-dhcp4' ]);
});

test('a backward clock jump past GRACE still flags an overdue item as bad', () => {
	let ha = { Dhcp4: { 'hooks-libraries': [ { library: 'libdhcp_ha.so', parameters: { 'high-availability': [
		{ peers: [ { name: 'one' }, { name: 'two' } ] } ] } } ] } };
	let state = { ...pair.empty(), enabled: true, changed: 1000, items: {
		dhcp4: { version: '1-a', time: 1000, author: 'one', history: [], content: sprintf('%J', ha) } } };

	pair.speak(state, 'one', 'node1', { dhcp4: { version: '1-a', state: 'runs' } }, []);

	let arrived = { dhcp4: { version: '1-a', at: 5000 } };
	let found = pair.verdict(state, 4000, arrived);

	equal(found.level, 'bad');
});

done();
