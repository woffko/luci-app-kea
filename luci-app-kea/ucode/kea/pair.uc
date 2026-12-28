// SPDX-License-Identifier: Apache-2.0

'use strict';

// One configuration of Kea for the nodes of a high availability pair.
//
// The nodes of a pair stand in for each other, so they have one
// configuration, and a difference between them is a fault. Two things are
// each node's own, because they say which node it is: its name among the
// peers ("this-server-name") and its own addresses to listen on. In the
// shared configuration a mark stands for them, and every node puts in what
// is its own.
//
// This module is the pure part: what is shared of a file, how a node makes
// its file from it, how two states of the pair become one, and what the
// state says about the pair. pairing.uc reads and writes with it.
//
// The state of the pair is
// {
//   enabled, changed,       whether the nodes are kept identical, and when
//                           that was last switched
//   seen,                   notes on replaced edits up to here were read
//   retry,                  when a user last asked to try again what a node
//                           refused
//   items: { NAME: { version, time, author, history: [], content } },
//   nodes: { NAME: { name, label, seq, since, left, items: { NAME: {...} },
//                    lost: [] } }
// }
// "since" is the "changed" of the pair the node took part in when it said
// that, "left" says that the application was removed from the node.
// An item is one of config.CONFIG_ORDER, or SERVICES. Every node keeps the
// state, and merge() makes one of two: of an item the later edit counts, of
// a node its own latest word. The result does not depend on the order in
// which states arrive or on how often, so the nodes end up with the same
// state whichever file the transport takes for the newer one.

import { match_line } from 'luci.kea.expr';
import * as jsonc from 'luci.kea.jsonc';
import * as net from 'luci.kea.net';
import { CONFIGS, CONFIG_ORDER } from 'luci.kea.config';

export const FORMAT = 1;

// Which daemons are switched on in /etc/config/kea. The DHCPv4 server is
// not among them: ha-cluster decides for the pair whether Kea or dnsmasq
// serves DHCPv4.
export const SERVICES = 'services';
export const SERVICE_NAMES = [ 'dhcp6', 'dhcp_ddns', 'ctrl_agent' ];

export const ITEMS = [ ...CONFIG_ORDER, SERVICES ];

// The marks that stand for what is a node's own.
const OWN_NAME = '@this-node';
const OWN_ADDRESS = '@';

// Bound ancestry separately from unread conflicts. When a node has
// this many unread notes, it waits before replacing another local edit.
const HISTORY_MAX = 64;
export const LOST_MAX = 32;
export const GRACE = 120;

// The states of an item on a node in which it does its part.
export const IN_FORCE = [ 'runs', 'off', 'stopped', 'absent' ];

function list(value) {
	return type(value) == 'array' ? value : [];
}

function text(value) {
	return type(value) == 'string' ? value : '';
}

function copy(value) {
	return json(sprintf('%J', value));
}

// ---- the shared part of a configuration -------------------------------------

// The relationships of high availability in the top-level object of a file.
function relations(root) {
	let found = [];

	for (let hook in list(root?.['hooks-libraries']))
		if (type(hook) == 'object' && match_line(trim(text(hook.library), ' \t\r\n'), /(^|\/)libdhcp_ha\.so$/))
			for (let relation in list(hook.parameters?.['high-availability']))
				if (type(relation) == 'object')
					push(found, relation);

	return found;
}

function root_of(name, parsed) {
	let root = type(parsed) == 'object' ? parsed[CONFIGS[name]?.root] : null;

	return type(root) == 'object' ? root : null;
}

// The names of the servers of a pair in a parsed file, sorted.
export function peer_names(name, parsed) {
	let names = {};

	for (let relation in relations(root_of(name, parsed)))
		for (let peer in list(relation.peers))
			if (text(peer?.name) != '')
				names[peer.name] = true;

	return sort(keys(names));
};

// The part of a parsed file that says who the servers of a pair are. What
// is asked about them here can be asked about it as well.
export function servers(name, parsed) {
	let found = relations(root_of(name, parsed));

	return length(found) ? { [CONFIGS[name].root]: { 'hooks-libraries': [
		{ library: 'libdhcp_ha.so', parameters: { 'high-availability': found } } ] } } : null;
};

function sorted(value) {
	if (type(value) == 'array')
		return map(value, sorted);

	if (type(value) != 'object')
		return value;

	let result = {};

	for (let key in sort(keys(value)))
		result[key] = sorted(value[key]);

	return result;
}

// What decides whether the servers of a pair reach each other, as a text to
// compare: where they are and how they prove who they are. The order of the
// peers and the timers have no part in it.
export function relations_text(name, parsed) {
	let proof = of => ({ user: of['basic-auth-user'], password: of['basic-auth-password'],
		file: of['basic-auth-password-file'], anchor: of['trust-anchor'], cert: of['cert-file'], key: of['key-file'] });

	return sprintf('%J', map(relations(root_of(name, parsed)), relation => ({
		...proof(relation),
		clients: relation['require-client-certs'],
		peers: sort(map(filter(list(relation.peers), peer => type(peer) == 'object'), peer =>
			sprintf('%J', { name: peer.name, url: peer.url, ...proof(peer) })))
	})));
};

// The name of this server in a parsed file, or ''.
export function own_name(name, parsed) {
	return text(relations(root_of(name, parsed))[0]?.['this-server-name']);
};

function is_v6(address) {
	return index(address, ':') >= 0;
}

function same_address(a, b) {
	if (is_v6(a) != is_v6(b))
		return false;

	return is_v6(a) ? net.ipv6_canonical(a) == net.ipv6_canonical(b) : a == b;
}

function in_network(address, network) {
	if (is_v6(address) != is_v6(network))
		return false;

	return is_v6(address) ? net.ip6_in_subnet(address, network) : net.ip_in_subnet(address, network);
}

function network_of(entry) {
	return net.network_of(entry.address, entry.prefix);
}

// "own" is what a node knows of itself: { name, addresses: [ { device,
// address, prefix } ] }, with the addresses that are configured on the
// node and not the virtual ones, which move between the nodes.

// The mark for an address of this node: "@" and its network. null for an
// address that is not this node's own.
function mark(own, device, address) {
	for (let entry in list(own?.addresses))
		if ((device == null || entry.device == device) && same_address(entry.address, address))
			return OWN_ADDRESS + network_of(entry);

	return null;
}

// This node's address for a mark: { address }, or { code, detail }. Of
// several in the network, the one that the present file of the node has.
//
// The mask has to be the same as well. With another one the file of this
// node would give another mark, which looks like an edit made here, and
// the nodes would hand the file back and forth for ever.
function unmark(own, device, value, present) {
	let network = substr(value, length(OWN_ADDRESS));
	let near = filter(list(own?.addresses), entry =>
		(device == null || entry.device == device) && in_network(entry.address, network));
	let found = map(filter(near, entry => network_of(entry) == network), entry => entry.address);

	for (let address in found)
		if (address in present)
			return { address };

	if (length(uniq(found)) > 1)
		return { code: 'ambiguous-address', detail: network };

	if (length(found))
		return { address: found[0] };

	let place = (device ? device + ' ' : '') + network;

	return length(near) ? { code: 'other-mask', detail: `${near[0].address}/${near[0].prefix}, ${place}` } :
		{ code: 'no-address', detail: place };
}

// The places of a file that may hold an address of the node, apart from the
// interfaces: [ { object, key } ].
function address_places(name, root) {
	let places = [];
	let add = (object, key) => {
		if (type(object) == 'object' && type(object[key]) == 'string')
			push(places, { object, key });
	};

	if (CONFIGS[name].dhcp)
		add(root['dhcp-ddns'], 'sender-ip');

	if (name == 'dhcp_ddns')
		add(root, 'ip-address');

	if (name == 'ctrl_agent')
		add(root, 'http-host');

	for (let socket in [ root['control-socket'], ...list(root['control-sockets']) ])
		add(socket, 'socket-address');

	return places;
}

function interface_list(root) {
	return list(root['interfaces-config']?.interfaces);
}

// The shared part of a file, from its text: { config, parsed } or
// { code, detail } when it has none.
export function share(name, content, own) {
	let read = jsonc.parse(content);
	let root = root_of(name, read.config);

	// Kea reads other files through a directive that is not JSON. Those
	// files are not passed on, so the partner would have another
	// configuration, or none.
	if (read.error)
		for (let token in jsonc.tokens(content))
			if (token.char == ord('<'))
				return { code: 'include' };

	if (!root)
		return { code: 'unreadable', detail: text(read.error) };

	let shared = copy(read.config);

	root = root_of(name, shared);

	for (let relation in relations(root)) {
		if (text(relation['this-server-name']) == '')
			return { code: 'no-name' };

		relation['this-server-name'] = OWN_NAME;
	}

	if (length(interface_list(root))) {
		let marks = {};

		root['interfaces-config'].interfaces = map(interface_list(root), entry => {
			let parts = split(text(entry), '/', 2);
			let own_mark = length(parts) == 2 ? mark(own, parts[0], parts[1]) : null;

			if (!own_mark)
				return entry;

			let marked = parts[0] + '/' + own_mark;

			marks[marked] = (marks[marked] ?? 0) + 1;

			return marked;
		});

		// With two addresses of one network, nobody could tell which of the
		// partner's addresses stands for which.
		for (let marked, count in marks)
			if (count > 1)
				return { code: 'two-addresses', detail: marked };
	}

	for (let place in address_places(name, root))
		place.object[place.key] = mark(own, null, place.object[place.key]) ?? place.object[place.key];

	return { config: shared, parsed: read.config };
};

// The host of a peer URL, without the brackets and the zone of an IPv6
// address.
function url_host(url) {
	let m = match_line(text(url), /^[A-Za-z]+:\/\/(\[([^\]%]+)(%[^\]]*)?\]|([^:\/]+))/);

	return m ? (m[2] || m[4]) : '';
}

// The name of the peer whose URL has an address of this node, or null.
function name_by_address(peers, own) {
	let here = filter(list(peers), peer => {
		let host = url_host(peer?.url);

		return host != '' && length(filter(list(own?.addresses), entry => same_address(entry.address, host))) > 0;
	});

	return length(here) == 1 ? (text(here[0].name) || null) : null;
}

// The name of this node among the peers of a relationship: by its address,
// otherwise the first of "names" that is one of them. null when neither
// tells.
function name_among(peers, own, names) {
	let found = name_by_address(peers, own);

	if (found)
		return found;

	for (let name in names)
		if (text(name) != '' && length(filter(list(peers), peer => peer?.name == name)))
			return name;

	return null;
}

// The name this node has in a parsed file by its addresses, or ''. What
// the file calls it does not matter: it may be a copy of the partner's.
export function name_here(name, parsed, own) {
	for (let relation in relations(root_of(name, parsed))) {
		let found = name_by_address(relation.peers, own);

		if (found)
			return found;
	}

	return '';
};

// The name this node should have in a parsed file, when the file calls it
// by that of another peer. null when all is well.
export function misnamed(name, parsed, own) {
	for (let relation in relations(root_of(name, parsed))) {
		let found = name_by_address(relation.peers, own);

		if (found && relation['this-server-name'] != found)
			return found;
	}

	return null;
};

// The configuration of this node, from the shared one: { config } or
// { code, detail }. "present" is the parsed file the node has now, or null.
export function adopt(name, shared, own, present) {
	let made = copy(shared);
	let root = root_of(name, made);

	if (!root)
		return { code: 'unreadable' };

	for (let relation in relations(root)) {
		if (relation['this-server-name'] != OWN_NAME)
			continue;

		let found = name_among(relation.peers, own, [ own?.name, own_name(name, present) ]);

		if (!found)
			return { code: 'not-a-peer', detail: join(', ', map(list(relation.peers), peer => text(peer?.name))) };

		relation['this-server-name'] = found;
	}

	let missing = null;
	let take = (device, value, now) => {
		let found = unmark(own, device, value, now);

		if (found.code)
			missing ??= found;

		return found.address;
	};

	if (length(interface_list(root))) {
		let now = map(interface_list(root_of(name, present) ?? {}), entry => split(text(entry), '/', 2)[1]);

		root['interfaces-config'].interfaces = map(interface_list(root), entry => {
			let parts = split(text(entry), '/' + OWN_ADDRESS, 2);

			if (length(parts) != 2)
				return entry;

			return parts[0] + '/' + take(parts[0], OWN_ADDRESS + parts[1], now);
		});
	}

	let used = map(address_places(name, root_of(name, present) ?? {}), place => place.object[place.key]);

	for (let place in address_places(name, root))
		if (index(place.object[place.key], OWN_ADDRESS) == 0)
			place.object[place.key] = take(null, place.object[place.key], used);

	return missing ?? { config: made };
};

// ---- comparing ---------------------------------------------------------------

// A shared configuration as a text that is the same for the same meaning:
// Kea does not look at the order of the keys of an object, nor at the order
// in which the peers of a pair are listed.
export function comparable(name, shared) {
	let value = copy(shared);

	for (let relation in relations(root_of(name, value)))
		if (type(relation.peers) == 'array')
			relation.peers = sort(relation.peers, (a, b) => {
				let left = text(a?.name);
				let right = text(b?.name);

				return left < right ? -1 : (left > right ? 1 : 0);
			});

	return sprintf('%J', sorted(value));
};

// ---- merging -----------------------------------------------------------------

export function empty() {
	return { enabled: false, changed: 0, seen: 0, ack: {}, retry: 0, items: {}, nodes: {} };
};

// Which of two versions of an item counts: the one edited later. A version
// made from another one is always later than it, see successor(), so the
// clocks of the nodes matter only for edits made without knowledge of each
// other.
export function later(a, b) {
	if (!a || !b)
		return a ?? b;

	if (a.time != b.time)
		return a.time > b.time ? a : b;

	if (a.version != b.version)
		return a.version > b.version ? a : b;

	if (a.content != b.content)
		return a.content > b.content ? a : b;

	return sprintf('%J', sorted(a)) >= sprintf('%J', sorted(b)) ? a : b;
};

// The times in a version that is not later than the one it was made from by the
// clock: see successor().
const TIMES_OF_EDIT = /^[0-9]+-((t[0-9a-f]{8})+)/;
const TIMES_MAX = 8;

function times_of_edit(version) {
	let times = match_line(text(version), TIMES_OF_EDIT)?.[1];

	return times ? map(slice(split(times, 't'), 1), time => hex(time)) : [];
}

// When an item was edited, as far as its version tells
export function edited_at(item) {
	return times_of_edit(item.version)[-1] ?? item.time;
};

// A new version of an item, made from "known" ({ version, time, history }
// or null) by the node "author" at "time"; "random" tells apart versions of
// the same second.
//
// It has to be later than "known", also when that is of a time to come. Then it
// is of the same time, and the time of the edit is in the version. later() goes
// by the version as a text: "t" is behind all that "random" may begin with, and of
// two edits made from "known" without knowledge of each other the later one counts.
//
// The time in "known" may be one to come as well, when a clock was ahead twice, by
// less the second time. So the new one goes behind those in "known" that are not
// earlier, and takes the place of the others: "1000-t0900...", "1000-t0900t0500...".
export function successor(known, author, time, random, content) {
	let version = `${time}-${random}`;

	if (known && time <= known.time) {
		let times = times_of_edit(known.version);
		let last = times[-1];

		while (length(times) && times[-1] < time)
			pop(times);

		// Clocks do not go back that often. One that stands still may be the reason.
		if (length(times) >= TIMES_MAX)
			times = [ ...slice(times, 0, TIMES_MAX - 1), last + 1 ];
		else
			push(times, time);

		version = sprintf('%d-%s%s', known.time, join('', map(times, at => sprintf('t%08x', at))), random);
		time = known.time;
	}

	return {
		version,
		time,
		author,
		history: known ? slice([ known.version, ...known.history ], 0, HISTORY_MAX) : [],
		content
	};
};

// Whether "item" was made with knowledge of "version".
export function follows(item, version) {
	return item.version == version || version in item.history;
};

export function merge(a, b) {
	if (!a || !b)
		return copy(a ?? b ?? empty());

	let result = empty();
	let newer = a.changed != b.changed ? (a.changed > b.changed ? a : b) : (a.enabled ? a : b);

	result.enabled = newer.enabled;
	result.changed = newer.changed;
	result.seen = max(a.seen, b.seen);

	for (let name in uniq([ ...keys(a.ack ?? {}), ...keys(b.ack ?? {}) ]))
		result.ack[name] = max(+a.ack?.[name] || 0, +b.ack?.[name] || 0);

	result.retry = max(a.retry, b.retry);

	for (let name in ITEMS) {
		let item = later(a.items?.[name], b.items?.[name]);

		if (item)
			result.items[name] = copy(item);
	}

	for (let name in uniq([ ...keys(a.nodes ?? {}), ...keys(b.nodes ?? {}) ])) {
		let left = a.nodes?.[name];
		let right = b.nodes?.[name];

		// Two words of a node with one number come from a node that lost its
		// memory. The text decides then, and with the keys in order, since
		// they are in the file: every node has to decide the same way.
		if (left && right && left.seq == right.seq)
			result.nodes[name] = copy(sprintf('%J', sorted(left)) >= sprintf('%J', sorted(right)) ? left : right);
		else
			result.nodes[name] = copy(!right || (left && left.seq > right.seq) ? left : right);
	}

	return result;
};

// The names of the nodes of the pair, from the shared configurations. The
// peers may have other names for DHCPv6 than for DHCPv4: they are the same
// nodes, and those for DHCPv4 count.
export function members(state) {
	for (let name in [ 'dhcp4', 'dhcp6' ]) {
		let found = state.items[name] ? peer_names(name, jsonc.parse(state.items[name].content).config) : [];

		if (length(found))
			return found;
	}

	return [];
};

// Say something about this node: its word replaces the former one when it
// differs. Returns whether it did.
export function speak(state, name, label, items, lost) {
	let old = state.nodes[name];
	let word = { name, label, seq: old?.seq ?? 0, since: state.changed, left: false, items,
		lost: lost ?? [] };

	if (old && sprintf('%J', sorted(old)) == sprintf('%J', sorted(word)))
		return false;

	word.seq++;
	state.nodes[name] = word;

	return true;
};

// The last word of a node that is taken out of the pair.
export function say_goodbye(state, name) {
	let old = state.nodes[name];

	if (old)
		state.nodes[name] = { ...old, seq: old.seq + 1, left: true, items: {}, lost: [] };
};

// ---- the file ------------------------------------------------------------------
//
// /etc/config/kea-pair: a UCI file, because ha-cluster passes on the files
// of /etc/config, and reload_config reads all of them.

const HEADER =
	'# The configuration of Kea that the nodes of a high availability pair share,\n' +
	'# kept by luci-app-kea and passed between the nodes by ha-cluster.\n' +
	'# Not to be edited: change the configuration of Kea on either node.\n';

function quoted(value) {
	return "'" + replace(`${value}`, "'", "'\\''") + "'";
}

function option(name, value) {
	return '\toption ' + name + ' ' + quoted(value) + '\n';
}

export function encode(state) {
	let out = HEADER + "\nconfig pair 'pair'\n" +
		option('format', FORMAT) +
		option('enabled', state.enabled ? 1 : 0) +
		option('changed', state.changed) +
		option('seen', state.seen) +
		option('ack', sprintf('%J', sorted(state.ack ?? {}))) +
		option('retry', state.retry);

	for (let name in ITEMS) {
		let item = state.items[name];

		if (!item)
			continue;

		out += '\nconfig item ' + quoted(name) + '\n' +
			option('version', item.version) +
			option('time', item.time) +
			option('author', item.author);

		for (let version in item.history)
			out += '\tlist history ' + quoted(version) + '\n';

		out += option('content', item.content);
	}

	// A server that is no longer a peer has nothing to say about the pair.
	let names = members(state);

	for (let name in sort(keys(state.nodes))) {
		if (length(names) && !(name in names))
			continue;

		let node = state.nodes[name];

		out += '\nconfig node\n' +
			option('name', name) +
			option('label', node.label) +
			option('seq', node.seq) +
			option('state', sprintf('%J', sorted({ items: node.items, lost: node.lost, since: node.since, left: node.left })));
	}

	return out;
};

// Times and counters. A longer number is damage, and must not become a time
// that no edit can ever be later than.
function number(value) {
	return match_line(text(value), /^[0-9]{1,11}$/) ? +value : 0;
}

function object(value) {
	return type(value) == 'object' ? value : {};
}

// The state in the sections of the file, as the uci module gives them.
// Returns { state } or { code }: "newer" for a file of a later release,
// "damaged" for one that is not the file of a pair.
export function decode(sections) {
	let state = empty();
	let head = filter(sections, section => section['.type'] == 'pair')[0];

	if (!head || number(head.format) < 1)
		return { code: 'damaged' };

	if (number(head.format) > FORMAT)
		return { code: 'newer' };

	state.enabled = head.enabled == '1';
	state.changed = number(head.changed);
	state.seen = number(head.seen);
	state.retry = number(head.retry);

	try {
		state.ack = object(json(text(head.ack) || '{}'));
	}
	catch (e) {
		return { code: 'damaged' };
	}

	for (let section in sections) {
		if (section['.type'] == 'item' && section['.name'] in ITEMS && text(section.version) != '') {
			let content = null;

			try {
				content = json(text(section.content));
			}
			catch (e) {
			}

			// Half an item is worse than none: the partner has the rest.
			if (type(content) != 'object')
				return { code: 'damaged' };

			state.items[section['.name']] = {
				version: section.version,
				time: number(section.time),
				author: text(section.author),
				history: slice(type(section.history) == 'string' ? [ section.history ] : list(section.history), 0, HISTORY_MAX),
				content: section.content
			};
		}
		else if (section['.type'] == 'node' && text(section.name) != '') {
			let said = {};

			try {
				said = object(json(text(section.state)));
			}
			catch (e) {
			}

			state.nodes[section.name] = {
				name: section.name,
				label: text(section.label),
				seq: number(section.seq),
				since: +said.since || 0,
				left: said.left == true,
				items: object(said.items),
				lost: slice(list(said.lost), 0, LOST_MAX)
			};
		}
	}

	return { state };
};

// The old scalar watermark remains readable on upgraded nodes. New
// acknowledgements advance only the nodes the user actually saw.
export function seen(state, node) {
	return max(state.seen, +state.ack?.[node] || 0);
};

// ---- what the state says -----------------------------------------------------

// What is wrong with the pair at the time "now":
// { level, problems: [ { node, item, code, detail, level } ],
//   lost: [ { node, item, time, by, backup, at } ] }
//
// The level is "ok" when every node has every item in force, "wait" while a
// change is on its way, and "bad" when it did not arrive or was refused.
//
// "arrived" says when this node first saw a version: { NAME: { version,
// at } }. How long a change is under way is measured from there, by one
// clock: the time in the item is of its author's, and may be ahead. Without
// it that time is used. "names" are the members, when they are known.
export function verdict(state, now, arrived, names) {
	let problems = [];
	let lost = [];

	names ??= members(state);

	// Nobody is in a configuration that is not there.
	if (!length(names))
		names = sort(keys(state.nodes));

	let overdue = (name, item) => {
		let since = arrived ? (arrived[name]?.version == item.version ? arrived[name].at : now) :
			max(item.time, state.changed);

		return now - since > GRACE || (arrived && since - now > GRACE);
	};

	// Whether another node runs what this one does not.
	let runs_on_other = (node, name, item) => length(filter(names, other => {
		let said = state.nodes[other]?.items?.[name];

		return other != node && said?.version == item.version && said.state == 'runs';
	})) > 0;

	// A change that is saved on one node and not applied there keeps the
	// other nodes waiting. That is one thing to tell, not two.
	let unapplied = {};

	for (let name in ITEMS)
		for (let node, word in state.nodes)
			if (word.items[name]?.state == 'written' && word.items[name].version == state.items[name]?.version &&
			    state.items[name].author == node)
				unapplied[name] = true;

	for (let node in names) {
		let word = state.nodes[node];

		if (word?.left) {
			push(problems, { node, item: 'dhcp4', code: 'left', detail: '', level: 'bad' });
			continue;
		}

		for (let name in ITEMS) {
			let item = state.items[name];
			let said = word?.items?.[name];

			if (!item && said?.state != 'blocked')
				continue;

			let current = said?.version == item?.version;
			let problem = { node, item: name, code: null, detail: text(said?.detail),
				level: item && overdue(name, item) ? 'bad' : 'wait' };

			if (said?.state == 'blocked' || (current && said.state in [ 'refused', 'failed' ])) {
				problem.code = text(said.code) || said.state;
				problem.level = 'bad';
			}
			else if (!word) {
				problem.code = 'silent';
			}
			else if (!current) {
				problem.code = 'behind';
			}
			else if (said.state == 'written') {
				problem.code = 'not-applied';
				problem.level = 'wait';
			}
			else if (said.state == 'waits') {
				if (said.code == 'author' && unapplied[name])
					continue;

				problem.code = text(said.code);
			}
			else if (said.state == 'starting') {
				problem.code = text(said.code) || 'starting';

				// Told not to answer: that lasts as long as it does, whatever
				// the age of the version.
				if (problem.code == 'disabled' && +said.at)
					problem.level = now - said.at > GRACE || said.at - now > GRACE ? 'bad' : 'wait';
			}
			else if (said.state == 'stopped' && runs_on_other(node, name, item)) {
				// It has the file, and is no stand-in all the same.
				problem.code = 'stopped';
				problem.level = 'bad';
			}
			else if (said.state == 'off' && !(name in SERVICE_NAMES) && runs_on_other(node, name, item)) {
				// Of the others the list of enabled daemons tells.
				problem.code = 'switched-off';
				problem.level = 'bad';
			}
			else if (said.state == 'absent' && !(name in SERVICE_NAMES) && runs_on_other(node, name, item)) {
				problem.code = 'not-installed';
				problem.detail = CONFIGS[name].binary;
				problem.level = 'bad';
			}

			if (problem.code)
				push(problems, problem);
		}

		for (let entry in list(word?.lost))
			if (type(entry) == 'object' && +entry.at > seen(state, node))
				push(lost, { node, ...entry });
	}

	let level = 'ok';

	for (let problem in problems)
		level = (level == 'bad' || problem.level == 'bad') ? 'bad' : 'wait';

	return { level, problems, lost };
};
