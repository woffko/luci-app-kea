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
//   nodes: { NAME: { name, label, seq, items: { NAME: {...} }, lost: [] } }
// }
// An item is one of config.CONFIG_ORDER, or SERVICES. Every node keeps the
// state, and merge() makes one of two: of an item the later edit counts, of
// a node its own latest word. The result does not depend on the order in
// which states arrive or on how often, so the nodes end up with the same
// state whichever file the transport takes for the newer one.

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

// How many former versions an item remembers, how many replaced edits a
// node, and for how long a change may be under way before it counts as a
// fault, in seconds.
const HISTORY_MAX = 64;
const LOST_MAX = 5;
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
		if (type(hook) == 'object' && match(trim(text(hook.library), ' \t\r\n'), /(^|\/)libdhcp_ha\.so$/))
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

// "own" is what a node knows of itself: { name, addresses: [ { device,
// address, prefix } ] }, with the addresses that are configured on the
// node and not the virtual ones, which move between the nodes.

// The mark for an address of this node: "@" and its network. null for an
// address that is not this node's own.
function mark(own, device, address) {
	for (let entry in list(own?.addresses))
		if ((device == null || entry.device == device) && same_address(entry.address, address))
			return OWN_ADDRESS + net.network_of(entry.address, entry.prefix);

	return null;
}

// This node's address for a mark. Of several in the network, the one that
// the present file of the node has.
function unmark(own, device, value, present) {
	let network = substr(value, length(OWN_ADDRESS));
	let found = map(filter(list(own?.addresses), entry =>
		(device == null || entry.device == device) && in_network(entry.address, network)), entry => entry.address);

	for (let address in found)
		if (address in present)
			return address;

	return found[0];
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

	for (let socket in list(root['control-sockets']))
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

// The host of a peer URL, without the brackets of an IPv6 address.
function url_host(url) {
	let m = match(text(url), /^[a-z]+:\/\/(\[([^\]]+)\]|([^:\/]+))/);

	return m ? (m[2] || m[3]) : '';
}

// The name of this node among the peers of a relationship: that of the peer
// whose URL has an address of this node, otherwise the name the node has
// now. null when neither tells.
function name_among(peers, own) {
	let here = filter(list(peers), peer => {
		let host = url_host(peer?.url);

		return host != '' && length(filter(list(own?.addresses), entry => same_address(entry.address, host))) > 0;
	});

	if (length(here) == 1)
		return text(here[0].name) || null;

	return length(filter(list(peers), peer => text(peer?.name) != '' && peer.name == own?.name)) ? own.name : null;
}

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

		let found = name_among(relation.peers, own);

		if (!found)
			return { code: 'not-a-peer', detail: join(', ', map(list(relation.peers), peer => text(peer?.name))) };

		relation['this-server-name'] = found;
	}

	let missing = null;

	if (length(interface_list(root))) {
		let now = map(interface_list(root_of(name, present) ?? {}), entry => split(text(entry), '/', 2)[1]);

		root['interfaces-config'].interfaces = map(interface_list(root), entry => {
			let parts = split(text(entry), '/' + OWN_ADDRESS, 2);

			if (length(parts) != 2)
				return entry;

			let address = unmark(own, parts[0], OWN_ADDRESS + parts[1], now);

			missing ??= address ? null : parts[0] + ' ' + parts[1];

			return parts[0] + '/' + address;
		});
	}

	for (let place in address_places(name, root)) {
		let value = place.object[place.key];

		if (index(value, OWN_ADDRESS) != 0)
			continue;

		let address = unmark(own, null, value, []);

		missing ??= address ? null : substr(value, length(OWN_ADDRESS));
		place.object[place.key] = address;
	}

	return missing ? { code: 'no-address', detail: missing } : { config: made };
};

// ---- comparing ---------------------------------------------------------------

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
	return { enabled: false, changed: 0, seen: 0, retry: 0, items: {}, nodes: {} };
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

	return a.version >= b.version ? a : b;
};

// A new version of an item, made from "known" ({ version, time, history }
// or null) by the node "author" at "time"; "random" tells apart versions of
// the same second.
export function successor(known, author, time, random, content) {
	if (known && time <= known.time)
		time = known.time + 1;

	return {
		version: `${time}-${random}`,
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
	result.retry = max(a.retry, b.retry);

	for (let name in ITEMS) {
		let item = later(a.items[name], b.items[name]);

		if (item)
			result.items[name] = copy(item);
	}

	for (let name in uniq([ ...keys(a.nodes), ...keys(b.nodes) ])) {
		let left = a.nodes[name];
		let right = b.nodes[name];

		// Two words of a node with one number do not happen in a pair that
		// works; the text decides then, the same way on every node.
		if (left && right && left.seq == right.seq)
			result.nodes[name] = copy(sprintf('%J', left) >= sprintf('%J', right) ? left : right);
		else
			result.nodes[name] = copy(!right || (left && left.seq > right.seq) ? left : right);
	}

	return result;
};

// The names of the nodes of the pair, from the shared configurations.
export function members(state) {
	let names = {};

	for (let name in [ 'dhcp4', 'dhcp6' ])
		if (state.items[name])
			for (let peer in peer_names(name, jsonc.parse(state.items[name].content).config))
				names[peer] = true;

	return sort(keys(names));
};

// Say something about this node: its word replaces the former one when it
// differs. Returns whether it did.
export function speak(state, name, label, items, lost) {
	let old = state.nodes[name];
	let word = { name, label, seq: old?.seq ?? 0, items, lost: slice(lost ?? [], 0, LOST_MAX) };

	if (old && sprintf('%J', sorted(old)) == sprintf('%J', sorted(word)))
		return false;

	word.seq++;
	state.nodes[name] = word;

	return true;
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
			option('state', sprintf('%J', sorted({ items: node.items, lost: node.lost })));
	}

	return out;
};

function number(value) {
	return match(text(value), /^[0-9]{1,15}$/) ? +value : 0;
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
				history: type(section.history) == 'string' ? [ section.history ] : list(section.history),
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
				items: object(said.items),
				lost: list(said.lost)
			};
		}
	}

	return { state };
};

// ---- what the state says -----------------------------------------------------

// What is wrong with the pair at the time "now":
// { level, problems: [ { node, item, code, detail, level } ],
//   lost: [ { node, item, time, by, backup, at } ] }
//
// The level is "ok" when every node has every item in force, "wait" while a
// change is on its way, and "bad" when it did not arrive or was refused.
export function verdict(state, now) {
	let problems = [];
	let lost = [];
	let names = members(state);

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

		for (let name in ITEMS) {
			let item = state.items[name];

			if (!item)
				continue;

			let said = word?.items?.[name];
			let current = said?.version == item.version;
			let late = now - max(item.time, state.changed) > GRACE;
			let problem = { node, item: name, code: null, detail: text(said?.detail), level: late ? 'bad' : 'wait' };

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
			}

			if (problem.code)
				push(problems, problem);
		}

		for (let entry in list(word?.lost))
			if (type(entry) == 'object' && +entry.at > state.seen)
				push(lost, { node, ...entry });
	}

	let level = 'ok';

	for (let problem in problems)
		level = (level == 'bad' || problem.level == 'bad') ? 'bad' : 'wait';

	return { level, problems, lost };
};
