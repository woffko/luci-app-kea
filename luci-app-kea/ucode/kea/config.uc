// SPDX-License-Identifier: Apache-2.0

'use strict';

import * as fs from 'fs';
import * as jsonc from 'luci.kea.jsonc';

// Reading, validating, writing, backing up and restoring the Kea
// configuration files.
//
// Every function takes a context made by context(). Tests pass a context
// with a temporary root and, where no Kea binary is available, their own
// validator.

// "root" is the name of the top-level object of the file. "hooks" marks the
// daemons whose binary has the stricter check "-T". "dhcp" marks the DHCP
// daemons, which have settings their check does not look at; see
// warnings().
export const CONFIGS = {
	dhcp4: {
		file: 'kea-dhcp4.conf',
		binary: 'kea-dhcp4',
		title: 'DHCPv4 server',
		instance: 'dhcp4',
		root: 'Dhcp4',
		hooks: true,
		dhcp: true
	},
	dhcp6: {
		file: 'kea-dhcp6.conf',
		binary: 'kea-dhcp6',
		title: 'DHCPv6 server',
		instance: 'dhcp6',
		root: 'Dhcp6',
		hooks: true,
		dhcp: true
	},
	dhcp_ddns: {
		file: 'kea-dhcp-ddns.conf',
		binary: 'kea-dhcp-ddns',
		title: 'DHCP DDNS',
		instance: 'dhcp-ddns',
		root: 'DhcpDdns'
	},
	ctrl_agent: {
		file: 'kea-ctrl-agent.conf',
		binary: 'kea-ctrl-agent',
		title: 'Control Agent',
		instance: 'ctrl-agent',
		root: 'Control-agent'
	}
};

// Kea 3 keeps its lease files and its log files in fixed directories of
// its build. These are the ones of the OpenWrt packages.
export const LEASE_DIR = '/var/lib/kea';
export const LOG_DIR = '/var/log/kea';

export const CONFIG_ORDER = [ 'dhcp4', 'dhcp6', 'dhcp_ddns', 'ctrl_agent' ];

// options.root       prefix for /etc and /var paths (tests)
// options.run_dir    Kea runtime directory, created before validation
// options.sbin_dir   where the Kea binaries are
// options.uci_dir    UCI configuration directory (tests)
// options.uci_savedir  UCI delta directory (tests)
// options.service_list  function(name) -> reply of "ubus call service list"
//                    (tests)
// options.network_dump  function() -> reply of "ubus call network.interface
//                    dump" (tests)
// options.validator  function(name, path) -> { valid, output } replacing the
//                    Kea binary (tests)
// options.clock      function() -> epoch seconds (tests)
// options.log_reader function(last) -> text of the system log: its last
//                    "last" messages, all for null (tests)
// options.control    function(name, command) -> reply of the daemon on its
//                    control socket (tests)
export function context(options) {
	let root = options?.root ?? '';

	return {
		root,
		conf_dir: root + '/etc/kea',
		backup_dir: root + '/etc/kea/backups',
		backup_keep: 10,
		api_password: root + '/etc/kea/kea-api-password',
		lease_dir: root + '/var/lib/kea',
		init_dir: root + '/etc/init.d',
		run_dir: options?.run_dir ?? '/var/run/kea',
		sbin_dir: options?.sbin_dir ?? '/usr/sbin',
		hooks_dir: options?.hooks_dir ?? '/usr/lib/kea/hooks',
		// The only directory Kea 3 runs a script of the run_script hook from
		scripts_dir: options?.scripts_dir ?? '/usr/share/kea/scripts',
		// The script of kea-dnsmasq-hosts that the run_script hook calls
		dns_hosts_script: options?.dns_hosts_script ?? root + '/usr/share/kea/scripts/kea-dnsmasq-hosts',
		uci_dir: options?.uci_dir,
		uci_savedir: options?.uci_savedir,
		service_list: options?.service_list,
		network_dump: options?.network_dump,
		validator: options?.validator,
		clock: options?.clock,
		log_reader: options?.log_reader,
		control: options?.control,
		service_event: options?.service_event,
		// How long a command of ha-cluster may take, in milliseconds
		cluster_timeout: options?.cluster_timeout ?? 15000,
		// Held while a Kea configuration file is changed; see locked()
		lock_file: options?.lock_file ?? root + '/var/run/luci-app-kea/config.lock',
		// The package database of apk, and a stand-in for "apk audit"
		// (tests); see setup.file_state()
		apk_db: options?.apk_db ?? root + '/lib/apk/db/installed',
		apk_audit: options?.apk_audit,
		lock_wait: options?.lock_wait ?? 10000
	};
};

export function shellquote(s) {
	return "'" + replace(s, "'", "'\\''") + "'";
};

export function is_file(path) {
	return fs.stat(path)?.type == 'file';
};

export function is_dir(path) {
	return fs.stat(path)?.type == 'directory';
};

// What tells one state of a file from another without reading it, or ''. A
// file is replaced as a whole here, which gives it another inode, so even
// two changes within one second show.
export function stat_revision(path) {
	let stat = fs.stat(path);

	return stat ? `${stat.inode}:${stat.mtime}:${stat.size}` : '';
};

// Editors may also rewrite a file in place, within one clock tick. Bind
// saves, reload receipts and rollback to the bytes as well as the inode.
// Reserve '' for absence and null for a file we could not fingerprint.
export function revision(path) {
	let stamp = stat_revision(path);

	if (!stamp)
		return '';

	let pipe = fs.popen('sha256sum < ' + shellquote(path), 'r');
	let digest = match(pipe?.read('line') ?? '', /^[0-9a-f]{64}/)?.[0];

	return pipe?.close() == 0 && digest && stamp == stat_revision(path) ? stamp + ':' + digest : null;
};

// Create a directory and its missing parents.
export function mkdir_p(path, mode) {
	let current = '';

	for (let part in split(path, '/')) {
		if (part == '')
			continue;

		current += '/' + part;

		if (!is_dir(current) && !fs.mkdir(current, mode) && !is_dir(current))
			return false;
	}

	return true;
};

// Write a file that only root can read. Kea configs can hold secrets.
export function write_private(path, content) {
	let file = fs.open(path, 'w', 0o600);

	if (!file)
		return false;

	let written = file.write(content);

	file.close();
	fs.chmod(path, 0o600);

	return written == length(content);
};

export function path(ctx, name) {
	return CONFIGS[name] ? ctx.conf_dir + '/' + CONFIGS[name].file : null;
};

export function binary(ctx, name) {
	return CONFIGS[name] ? ctx.sbin_dir + '/' + CONFIGS[name].binary : null;
};

// The Kea binaries need their runtime directory even to check a file.
export function ensure_run_dir(ctx) {
	if (!is_dir(ctx.run_dir))
		mkdir_p(ctx.run_dir, 0o750);

	fs.chmod(ctx.run_dir, 0o750);
};

// The messages of the error lines in the output of a Kea binary, without
// their log prefix.
export function error_lines(output) {
	let lines = [];

	for (let line in split(output ?? '', '\n')) {
		let m = match(line, /^[0-9-]+ [0-9:.]+ +(ERROR|FATAL) +\[[^\]]*\] +(.+)$/);

		if (m && index(lines, m[2]) < 0)
			push(lines, m[2]);
	}

	return lines;
};

function run_check(bin, flag, file) {
	let pipe = fs.popen(shellquote(bin) + ' ' + flag + ' ' + shellquote(file) + ' 2>&1', 'r');

	if (!pipe)
		return null;

	let output = pipe.read('all') ?? '';
	let rc = pipe.close();

	return { valid: rc == 0, output: rtrim(output, '\n') };
}

// Check a config file with the Kea binary. Returns { valid, output }.
//
// The DHCP daemons are asked with "-T", which also loads the hook libraries
// and lets them check their parameters; "-t" does not look at hook
// parameters at all. The other daemons only know "-t".
export function validate_file(ctx, name, file) {
	if (!CONFIGS[name])
		return { valid: false, output: 'unknown config name' };

	if (ctx.validator)
		return ctx.validator(name, file);

	let bin = binary(ctx, name);

	if (!fs.access(bin, 'x'))
		return { valid: false, output: 'binary is not installed: ' + bin };

	if (!is_file(file))
		return { valid: false, output: 'config file does not exist: ' + file };

	ensure_run_dir(ctx);

	let check = CONFIGS[name].hooks ? run_check(bin, '-T', file) : null;

	// A binary that does not know "-T" answers with its usage text.
	if (!check || (!check.valid && match(check.output, /Usage: /) && !match(check.output, /-T file/)))
		check = run_check(bin, '-t', file);

	if (!check)
		return { valid: false, output: 'failed to run ' + bin };

	// A hook reports its own error and Kea then only says that a hook
	// failed to load, so the reason is not the last line. Put it first.
	let errors = check.valid ? [] : error_lines(check.output);

	if (length(errors))
		check.output = join('\n', errors) + '\n\n' + check.output;

	return check;
};

// ---- what the check of the Kea binary does not see -------------------------

// The top-level object of a configuration text, or null.
function root_of(name, content) {
	let parsed = jsonc.parse(content ?? '');
	let root = type(parsed.config) == 'object' ? parsed.config[CONFIGS[name]?.root] : null;

	return type(root) == 'object' ? root : null;
}

// The directory of a path as Kea takes it: the text before the last slash,
// unchanged. null for a name without a slash.
function directory(path) {
	let at = rindex(path, '/');

	return at < 0 ? null : substr(path, 0, at);
}

// The outputs of the loggers: [ { logger, output } ]. Kea 3.0 still reads
// the older spelling "output_options".
function logger_outputs(root) {
	let outputs = [];

	for (let logger in (type(root.loggers) == 'array' ? root.loggers : [])) {
		if (type(logger) != 'object')
			continue;

		let options = logger['output-options'] ?? logger['output_options'];

		for (let option in (type(options) == 'array' ? options : []))
			if (type(option) == 'object' && type(option.output) == 'string')
				push(outputs, { logger: `${logger.name ?? ''}`, output: option.output });
	}

	return outputs;
}

// The peers of every high availability relationship of a configuration:
// [ { name, url } ], from the parameters of the hook library.
function ha_peers(root) {
	let peers = [];

	for (let hook in (type(root['hooks-libraries']) == 'array' ? root['hooks-libraries'] : [])) {
		if (type(hook) != 'object' || !match(`${hook.library ?? ''}`, /(^|\/)libdhcp_ha\.so$/))
			continue;

		let relations = hook.parameters?.['high-availability'];

		for (let relation in (type(relations) == 'array' ? relations : []))
			for (let peer in (type(relation?.peers) == 'array' ? relation.peers : []))
				if (type(peer) == 'object' && type(peer.url) == 'string')
					push(peers, { name: `${peer.name ?? ''}`, url: peer.url });
	}

	return peers;
}

function log_kind(output) {
	if (output == 'syslog' || index(output, 'syslog:') == 0)
		return 'syslog';

	return output in [ 'stdout', 'stderr' ] ? 'console' : 'file';
}

// Settings that the check of the Kea binary accepts, also with "-T", and
// that keep the daemon from serving. Measured with Kea 3.0.4.
//
// With the effect "no-start", the daemon exits when it starts:
//
// - "lease-path": a lease file whose directory is not LEASE_DIR. Kea
//   compares the text before the last slash, so "/var/lib/kea//x" and a
//   subdirectory are refused as well. A name without a slash is placed in
//   LEASE_DIR. The name is not looked at when the leases are not written
//   ("persist").
// - "log-path": a log file whose directory is not LOG_DIR, by the same
//   comparison. The entry also names its logger.
//
// With the effect "no-listen", the daemon may run without listening:
//
// - "socket-retries": interfaces to listen on, and no retries for opening
//   the sockets. Kea opens its sockets once, when it starts. At boot it is
//   started while an interface may not be ready, then opens nothing, and
//   stays that way.
// - "subnet-interface": a subnet bound to an interface (the "interface" of
//   the subnet or of its shared network) that interfaces-config does not
//   list. Kea takes it and answers nobody there. The entry names the
//   interface.
//
// With the effect "no-pair", the servers of a high availability pair
// cannot reach each other:
//
// - "ha-url-port": the URL of a peer without a port, or with port 0. The
//   hook takes it; a server then listens on a port chosen at random and
//   connects to port 0 of its partner. Both end up in the state
//   partner-down, each serving as if alone. The entry names the peer.
//
// Only the DHCP daemons are affected: kea-dhcp-ddns and kea-ctrl-agent
// refuse such a log file in their check and listen on no interface.
//
// Returns a list of { code, effect, value, ... }.
export function warnings(ctx, name, content) {
	let found = [];
	let root = CONFIGS[name]?.dhcp ? root_of(name, content) : null;

	if (!root)
		return found;

	let database = root['lease-database'];

	if (type(database) == 'object' && (database.type ?? 'memfile') == 'memfile' &&
	    database.persist !== false && type(database.name) == 'string') {
		let dir = directory(database.name);

		if (dir != null && (dir != LEASE_DIR || substr(database.name, -1) == '/'))
			push(found, {
				code: 'lease-path',
				effect: 'no-start',
				value: database.name,
				directory: LEASE_DIR
			});
	}

	for (let item in logger_outputs(root)) {
		let dir = log_kind(item.output) == 'file' ? directory(item.output) : null;

		if (dir != null && dir != LOG_DIR)
			push(found, {
				code: 'log-path',
				effect: 'no-start',
				value: item.output,
				logger: item.logger,
				directory: LOG_DIR
			});
	}

	for (let peer in ha_peers(root)) {
		let m = match(peer.url, /^[a-z]+:\/\/(\[[^\]]*\]|[^\/:]*)(:([0-9]*))?(\/.*)?$/);

		if (m && !(+m[3] > 0))
			push(found, { code: 'ha-url-port', effect: 'no-pair', value: peer.url, peer: peer.name });
	}

	let listen = root['interfaces-config'];

	if (type(listen) == 'object' && type(listen.interfaces) == 'array' && length(listen.interfaces) &&
	    !(+listen['service-sockets-max-retries'] > 0))
		push(found, {
			code: 'socket-retries',
			effect: 'no-listen',
			value: join(', ', map(listen.interfaces, entry => `${entry}`))
		});

	// A subnet bound to an interface that Kea does not listen on: Kea takes
	// it, and nobody on that interface gets an answer. An entry of the list
	// may be "device" or "device/address"; "*" is every interface.
	let listed = map(type(listen?.interfaces) == 'array' ? listen.interfaces : [], entry => split(`${entry}`, '/')[0]);

	if (!('*' in listed)) {
		let bound = [];
		let subnets_key = name == 'dhcp4' ? 'subnet4' : 'subnet6';

		for (let subnet in (type(root[subnets_key]) == 'array' ? root[subnets_key] : []))
			push(bound, [ subnet, null ]);

		for (let network in (type(root['shared-networks']) == 'array' ? root['shared-networks'] : []))
			for (let subnet in (type(network?.[subnets_key]) == 'array' ? network[subnets_key] : []))
				push(bound, [ subnet, network ]);

		for (let pair in bound) {
			let device = pair[0]?.interface ?? pair[1]?.interface;

			if (type(device) == 'string' && device != '' && !(device in listed))
				push(found, { code: 'subnet-interface', effect: 'no-listen', value: `${pair[0]?.subnet ?? ''}`, interface: device });
		}
	}

	return found;
};

// The path of the control socket a daemon is configured with, or null.
// Kea takes one "control-socket" or a list "control-sockets"; a name
// without a directory is in its runtime directory.
export function control_socket(ctx, name, content) {
	let root = root_of(name, content);

	if (!root)
		return null;

	let entries = type(root['control-sockets']) == 'array' ?
		root['control-sockets'] : [ root['control-socket'] ];

	for (let entry in entries) {
		if (type(entry) != 'object' || (entry['socket-type'] ?? 'unix') != 'unix')
			continue;

		let path = entry['socket-name'];

		if (type(path) == 'string' && path != '')
			return index(path, '/') == 0 ? path : ctx.run_dir + '/' + path;
	}

	return null;
};

// Where the loggers of a configuration write, each output once:
// [ { output, kind, path, lost } ]. "kind" is "syslog", "console" (standard
// output or error, which procd passes on to the system log) or "file". A
// file has its "path"; "lost" says that it belongs in LOG_DIR and that
// directory does not exist, in which case Kea writes no log at all.
// Without loggers Kea writes to its standard output.
export function log_outputs(ctx, name, content) {
	let root = root_of(name, content);
	let result = [];
	let seen = {};

	if (!root)
		return result;

	let outputs = logger_outputs(root);

	if (!length(outputs))
		outputs = [ { output: 'stdout' } ];

	for (let item in outputs) {
		if (seen[item.output])
			continue;

		seen[item.output] = true;

		let kind = log_kind(item.output);
		let entry = { output: item.output, kind };

		if (kind == 'file') {
			let dir = directory(item.output);

			entry.path = dir == null ? LOG_DIR + '/' + item.output : item.output;
			entry.lost = (dir == null || dir == LOG_DIR) && !is_dir(ctx.root + LOG_DIR);
		}

		push(result, entry);
	}

	return result;
};

// ---- what a reader sees, and what a writer may write ------------------------

// The value that stands for a secret in what a user with read access gets.
export const MASK = '********';

// Members whose value is a secret: "password", "secret" and any name that
// ends in "-password" or "-secret" (the TSIG keys of kea-dhcp-ddns, the
// clients of the control agent, the peers of high availability, database
// connections). A name ending in "-file" is a path and stays. Kea knows
// neither "_password" nor "Password", and quotes them when it says so.
// The last letter comes first: a large file has ten thousands of names.
function secret_member(name) {
	return substr(name, -1) in [ 'd', 't', 'D', 'T' ] && match(name, /(^|[-_])(password|secret)$/i) != null;
}

// The password in a URL. Kea takes none there and quotes the URL when it
// refuses it. Without a limit a long line of letters takes seconds.
const URL_PASSWORD = /([A-Za-z][A-Za-z0-9+.-]{0,30}:\/\/[^\/ \t\r\n:@"]*:)([^\/ \t\r\n@"]+)@/g;

// The name of a member as Kea reads it, from what is between its quotes
function decoded(name) {
	try {
		return index(name, '\\') < 0 ? name : `${json(`"${name}"`)}`;
	}
	catch (e) {
		return name;
	}
}

// What stands for no secret: a value that is no string, and a remark on it
const NO_STRING = /^(null|true|false)[ \t]*((\/\/|#|\/\*).*)?$/;

// The place behind the blanks from "at" on
function skip_blanks(content, at) {
	while (ord(content, at) in [ 32, 9, 10, 13 ])
		at++;

	return at;
}

// The place behind the blanks and comments from "at" on. There may be quotes
// in a comment. One that has no end is none. "known" holds what was found from
// a place on before: thousands of names may stand in front of the same ones.
function skip_comments(content, at, known) {
	let passed = [];

	while (true) {
		at = skip_blanks(content, at);

		if (known[at] != null) {
			at = known[at];
			break;
		}

		let two = substr(content, at, 2);
		let line = substr(two, 0, 1) == '#' || two == '//';

		if (!line && (two != '/*' || known.open))
			break;

		let sign = substr(two, 0, 1) == '#' ? 1 : 2;
		let size = index(substr(content, at + sign), line ? '\n' : '*/');

		if (size < 0 && !line) {
			known.open = true;
			break;
		}

		push(passed, at);
		at = size < 0 ? length(content) : at + sign + size + (line ? 1 : 2);
	}

	for (let place in passed)
		known[place] = at;

	return at;
}

// The place behind the string that begins at "at", or 0 when it does not end
// in its line
function string_end(content, at) {
	at++;

	while (at < length(content) && !(ord(content, at) in [ 34, 10, 13 ]))
		at += ord(content, at) == 92 ? 2 : 1;

	return ord(content, at) == 34 ? at + 1 : 0;
}

// Whether a string is the name of the next member: it has a colon behind it.
function is_name(content, end) {
	return end > 0 && ord(content, skip_blanks(content, end)) == 58;
}

// The place of the value in a broken text, where signs too many may stand in
// front of it: another colon, or quotes with nothing between them but a comma
// or a comment. Behind such quotes there has to be a string that is no name.
function skip_strays(content, at, known) {
	while (true) {
		if (ord(content, at) in [ 58, 61 ]) {
			at = skip_comments(content, at + 1, known);
			continue;
		}

		let quotes = match(substr(content, at, 100), /^(",?"|"[ \t]*(\/\/|#|\/\*|[\r\n]))/);

		if (!quotes)
			return at;

		let next = skip_comments(content, at + (quotes[2] ? 1 : length(quotes[0])), known);
		let end = ord(content, next) == 34 ? string_end(content, next) : 0;

		if (!end || is_name(content, end))
			return at;

		at = next;
	}
}

// The places where "pattern" is found in a text: [ { at, end, found } ]
function places_of(content, pattern) {
	let all = match(content, pattern) ?? [];
	let result = [];
	let at = 0;

	for (let i, part in length(all) ? split(content, pattern) : []) {
		at += length(part);

		if (all[i]) {
			push(result, { at, end: at + length(all[i][0]), found: all[i] });
			at += length(all[i][0]);
		}
	}

	return result;
}

// All in a text that looks like a comment, also between quotes. With one quote
// too many or too few nobody can tell what is between them.
function comments_like(content) {
	let found = [];
	let done = 0;

	for (let sign in places_of(content, /\/\*|\/\/|#/g)) {
		if (sign.at < done)
			continue;

		let block = sign.found[0] == '/*';
		let size = index(substr(content, sign.end), block ? '*/' : '\n');

		done = size < 0 ? length(content) : sign.end + size + (block ? 2 : 0);
		push(found, { start: sign.at, end: done });
	}

	return found;
}

// What is written in the comments of a text: { start, text, parts } for those
// with nothing but blanks between them. A piece of a file is often commented out
// line by line, and goes on in the next one. The text has a blank for each sign
// that makes it a comment, so that every place in it is one in the file.
// "parts" are the places [ from, to ] of what is in each of the comments.
function commented(content, comments) {
	let found = [];
	let last = null;

	for (let token in comments) {
		let all = substr(content, token.start, token.end - token.start);
		let block = substr(all, 0, 2) == '/*';
		let open = substr(all, 0, 1) == '#' ? 1 : 2;
		let closed = block && length(all) > 3 && substr(all, -2) == '*/' ? 2 : 0;
		let text = substr(all, open, length(all) - open - closed);

		// Stars in front of a line and at the end belong to the looks of the
		// comment, but for those that stand for a secret, also right behind one or
		// two such stars.
		if (block)
			text = replace(replace(text, /(^|\n[ \t]*)(\*+)/g, (all, lead, stars) =>
				length(stars) in [ 8, 9, 10 ] ? lead + substr('  ', 0, length(stars) - 8) + MASK :
				lead + replace(stars, /\*/g, ' ')), /([ \t])(\*+)$/, (all, lead, stars) =>
				stars == MASK ? all : lead + replace(stars, /\*/g, ' '));

		// Nothing in it goes on behind its end.
		text = substr('  ', 0, open) + text + substr('\n ', 0, closed);

		if (last && skip_blanks(content, last.end) == token.start)
			push(last.text, substr(content, last.end, token.start - last.end), text);
		else
			push(found, last = { start: token.start, text: [ text ], parts: [] });

		push(last.parts, [ token.start + open, token.end - closed ]);
		last.end = token.end;
	}

	return map(found, piece => ({ ...piece, text: join('', piece.text) }));
}

// A string, and what it is the name of
const STRING = /"((\\.|[^"\\\r\n])*)"([ \t]*:[ \t]*("(\\.|[^"\\\r\n])*")?)?/g;

// The strings between "from" and "to" that are neither the name of a member nor
// its value, unless the member is a secret one
function strings_in(content, from, to) {
	return map(filter(places_of(substr(content, from, to - from), STRING), place => (place.found[3] ?? '') == ''),
		place => ({ start: from + place.at, value: from + place.at, end: from + place.end, remark: true }));
}

// The end of the line that has "at" in it
function line_end(content, at) {
	let size = index(substr(content, at), '\n');

	return size < 0 ? length(content) : at + size;
}

// The strings in the remarks on the member whose name ends in front of "at": in
// front of its value and behind it in the same line. It may be what the value was
// before. A remark in words stays, nobody can tell what is in it. "seen" is what
// was looked at already. "behind" gets the place of the comment that is next to the
// value or below it, for the lines there: see strings_below().
function remarked(content, at, seen, behind) {
	let found = [];
	let colon = false;
	let valued = false;
	let lines = false;
	let comma = false;
	let last = -1;

	while (true) {
		let from = at;

		at = skip_blanks(content, at);
		lines = lines || (comma && index(substr(content, from, at - from), '\n') >= 0);

		let two = substr(content, at, 2);
		let first = substr(two, 0, 1);

		if (first == '#' || two == '//' || two == '/*') {
			let sign = first == '#' ? 1 : 2;
			let size = index(substr(content, at + sign), two == '/*' ? '*/' : '\n');
			let end = size < 0 ? length(content) : at + sign + size;

			// One that follows another is in the same piece.
			if (valued && behind && (last < 0 || skip_blanks(content, last) != at))
				push(behind, at);

			if (lines || (!valued && seen.at[at]))
				break;

			if (!valued)
				seen.at[at] = true;

			if (at >= seen.to)
				push(found, ...strings_in(content, at, end));

			seen.to = max(seen.to, end);
			at = end + (two == '/*' && size >= 0 ? 2 : 0);
			last = valued ? at : -1;
		}
		else if (!valued && first == ':') {
			colon = true;
			at++;
		}
		else if (valued && !comma && first == ',') {
			comma = true;
			at++;
		}
		else if (first == '"') {
			let end = string_end(content, at);

			if (!end || is_name(content, end) || valued)
				break;

			valued = true;
			at = end;
		}
		else {
			let plain = valued || !colon ? null : match(substr(content, at, 100), /^('[^'\r\n]*'|[^] \t\r\n,{}["\/#]+)/);

			if (!plain)
				break;

			valued = true;
			at += length(plain[0]);
		}
	}

	return found;
}

// The strings in a comment from "at" on, line by line, as far as they may be
// about the secret member in front of it: up to a line that begins with a member
// or with a bracket.
function strings_below(text, at) {
	let found = [];

	while (at < length(text)) {
		let end = line_end(text, at);

		if (match(substr(text, at, min(end - at, 400)), /^[ \t,]*([][{}]|"(\\.|[^"\\\r\n])*"[ \t]*:)/))
			break;

		push(found, ...strings_in(text, at, end));
		at = end + 1;
	}

	return found;
}

// The value of a member whose name ends in front of "at", or null when it has
// none: { start, value, end }. Without quotes it is all up to the end of the
// line or of the member, and "start" is that of the comments in front of it.
// In a "broken" text quotes may be anywhere. With "colonless" the colon may be
// missing as well.
function loose_value(content, at, known, broken, colonless) {
	let start = skip_comments(content, at, known);

	if (ord(content, start) == 58 || (broken && ord(content, start) == 61))
		start = skip_blanks(content, start + 1);
	else if (!colonless)
		return null;

	if (match(substr(content, start, 1), /^([],{}[]|$)/))
		return null;

	let value = skip_comments(content, start, known);

	// Of a text that is in order this is a number or a list, or a string that
	// was found before.
	if (!broken) {
		let plain = match(substr(content, value, 100), /^[^] \t\r\n,:"\/#{}[]+/);

		return plain ? { start, value, end: value + length(plain[0]) } : null;
	}

	value = skip_strays(content, value, known);

	let first = ord(content, value);
	let end = first == 34 ? string_end(content, value) : 0;

	// What is a name is the next one, and a list or an object is no secret. Then
	// what looks like comments in front of it may be the value: #x is one to Kea.
	if (is_name(content, end) || match(substr(content, value, 1), /^([],{}[]|$)/)) {
		end = value;

		while (end > start && ord(content, end - 1) in [ 32, 9, 10, 13 ])
			end--;

		return end > start ? { start, value: start, end } : null;
	}

	// What is in front of a string may be the value of a member in a comment.
	if (end && !match(substr(content, end, 100), end - value == 2 ? /^[ \t]*[^] \t\r\n,}]/ :
	    /^[ \t]*[^] \t\r\n,}\/#]/))
		return { start, value, end };

	// Nobody knows where one ends that has a quote too few or too many.
	let stops = ord(content, value) == 34 ? [ 10, 13 ] : [ 10, 13, 44, 123, 125 ];

	end = value;

	while (end < length(content) && !(ord(content, end) in stops))
		end++;

	return { start, value, end };
}

// What the name of a secret member ends with, also with escapes in it
const SECRET_WORD = /password|secret/ig;
const ESCAPED_WORD = /(p|\\u00[57]0)(a|\\u00[46]1)(s|\\u00[57]3)(s|\\u00[57]3)(w|\\u00[57]7)(o|\\u00[46]f)(r|\\u00[57]2)(d|\\u00[46]4)|(s|\\u00[57]3)(e|\\u00[46]5)(c|\\u00[46]3)(r|\\u00[57]2)(e|\\u00[46]5)(t|\\u00[57]4)/ig;

// A member in a comment that is written out as one is: from behind its name, a
// colon and one value, with the end of the line, of the member or a remark next
const PLAIN_VALUE = /^([ \t]*[:=][ \t]*)("(\\.|[^"\\\r\n])*"|\*{8}|[^] \t\r\n,{}["'\/#:*]+)[ \t\r]*([],}\n]|\/\/|#|\/\*|$)/;
const PLAIN_LIMIT = 4000;

// The same outside of comments, where a value without quotes may have blanks in it
const PLAIN_WORDS = /^([ \t]*[:=][ \t]*)([^] \t\r\n,{}["'\/#:*]([^],{}["\/#:\r\n]*[^] \t\r\n,{}["\/#:])?)[ \t\r]*([],}\n]|$)/;

// The name of a member at the beginning of a line, behind the signs that may be there
const FIRST_MEMBER = /^[] \t,{}[]*"((\\.|[^"\\\r\n])*)"[ \t]*:/;

// A colon with nothing in front of it but comments and their signs, in whatever way
// one reads those
const FIRST_COLON = /^[ \t\r*\/#]*([^*]*\*+\/[ \t\r*\/#]*)*[:=]/;

// Whether a value or the colon in front of it is at that place of a comment
function value_at(text, at) {
	return ord(text, at) in [ 34, 39, 58, 61 ] || substr(text, at, 8) == MASK;
}

// The place behind all from "at" on that may stand in front of a colon or a value
// in a comment: blanks, comments, and the signs of some that are none
function skip_signs(text, at, known) {
	while (true) {
		let next = skip_comments(text, at, known);

		if (!(ord(text, next) in [ 42, 47 ]) || value_at(text, next))
			return next;

		at = next + 1;
	}
}

// The place of a colon that comes first in the line from "at" on, or -1
function first_colon(line, at) {
	let found = match(line, FIRST_COLON);

	return found ? at + length(found[0]) - 1 : -1;
}

// What to go by in a piece of commented text: the lines that begin with a colon,
// whatever comments are in front of it, and those that begin with the name of a
// member that is no secret, as lists of places
function landmarks(piece) {
	let marks = { colons: [], members: [] };
	let at = 0;

	while (at <= length(piece.text)) {
		let end = line_end(piece.text, at);
		let line = substr(piece.text, at, min(end - at, 400));
		let colon = first_colon(line, at);
		let name = match(line, FIRST_MEMBER)?.[1];

		if (colon >= 0)
			push(marks.colons, colon);

		if (name != null && !secret_member(decoded(name)))
			push(marks.members, at);

		at = end + 1;
	}

	return marks;
}

// How far the value of a secret member may go in a commented piece that is not
// written out plainly, with the name ending in front of "at": the place where all
// is hidden to, or 0 when the name is only mentioned. That is up to the first line
// that begins with another member and has a value in front of it. Comments in
// comments may hold anything: what may be read in two ways counts as the secret.
function hidden_to(piece, at, known) {
	let text = piece.text;

	piece.marks ??= landmarks(piece);

	let colons = piece.marks.colons, members = piece.marks.members;

	while (length(colons) && colons[0] < at)
		shift(colons);

	while (length(members) && members[0] < at)
		shift(members);

	let value = at + length(match(substr(text, at, PLAIN_LIMIT), /^[ \t\r\n\/#]*/)[0]);

	if (!value_at(text, value))
		value = first_colon(substr(text, at, min(line_end(text, at) - at, 400)), at);

	if (value < 0)
		value = skip_signs(text, at, known);

	if (!value_at(text, value) && (!length(colons) || (length(members) && members[0] < colons[0])))
		return 0;

	let closed = at;

	// The next member is no value, not even of one that has none.
	for (let member in members) {
		// A comment in it that goes on over that line holds that member.
		while (closed < member) {
			let open = index(substr(text, closed, member - closed), '/*');

			if (open < 0)
				break;

			let size = index(substr(text, closed + open + 2), '*/');

			if (size < 0)
				return length(text);

			closed += open + size + 4;
		}

		if (closed <= member)
			return member;
	}

	return length(text);
}

// The places of what is secret in a piece of commented text: the values, what may
// be one, and the remarks on them. "remark" is as replace_loose() passes it on.
function secrets_in(piece, word) {
	let text = piece.text;
	let found = [];
	let hidden = [];
	let known = {};
	let seen = { to: 0, at: {} };

	for (let name in places_of(text, word)) {
		let behind = substr(text, name.end, 100);

		if (match(behind, /^[A-Za-z0-9._-]/))
			continue;

		let at = name.end + length(match(behind, /^[\\"']*/)[0]);

		// This is no member of a configuration, or its name has lost a quote.
		if (at == name.end && !match(substr(text, max(0, at - 100), min(at, 100)), /(^|[^\\A-Za-z0-9._-])"[A-Za-z0-9._\\-]*$/)) {
			let value = loose_value(text, at, known, true, false);
			let alone = value ? substr(text, value.value, value.end - value.value) : '';

			// A remark stays in front of a value in quotes.
			if (value && match(alone, /^"(\\.|[^"\\])*"$/))
				value.start = value.value;

			if (value && !match(alone, NO_STRING))
				push(found, { ...value, remark: true });

			push(found, ...remarked(text, at, seen));

			// In words: what is in quotes in the rest of the line may be it. That goes
			// for a word outside of quotes only.
			let line = rindex(substr(text, 0, at), '\n') + 1;

			if (length(split(substr(text, line, at - line), '"')) % 2)
				push(found, ...strings_in(text, at, line_end(text, at)));

			continue;
		}

		let ahead = substr(text, at, PLAIN_LIMIT);
		let plain = match(ahead, PLAIN_VALUE) ?? (piece.live ? match(ahead, PLAIN_WORDS) : null);

		if (plain && (length(plain[0]) < PLAIN_LIMIT || at + PLAIN_LIMIT >= length(text))) {
			let start = at + length(plain[1]);
			let end = start + length(plain[2]);

			if (!match(plain[2], NO_STRING))
				push(found, { start, value: start, end });

			// Nothing but a remark in the rest of its line
			if (match(substr(text, end, 100), /^[ \t\r,]*([\n#]|\/\/|\/\*|$)/)) {
				let below = line_end(text, end);

				push(found, ...strings_in(text, end, below), ...strings_below(text, below + 1));
			}

			continue;
		}

		let to = hidden_to(piece, at, known);

		if (!to)
			continue;

		let from = at + length(match(substr(text, at, 100), /^[ \t]*[:=]?/)[0]);

		if (length(hidden) && hidden[-1].to >= from)
			hidden[-1].to = max(hidden[-1].to, to);
		else
			push(hidden, { from, to });
	}

	for (let part in hidden) {
		// Kea quotes the value. That is one of the strings, and nobody knows which
		// of them, or what is there without quotes, surely so when there is none.
		// One or two characters are in every message, and so are addresses, but an
		// address that stands there alone is the value.
		let strings = strings_in(text, part.from, part.to);

		for (let place in strings) {
			let alone = substr(text, place.start, place.end - place.start);

			let common = length(alone) < 5 || (length(strings) > 1 && match(alone, /:\/\/|^"[0-9]+[.:][0-9.:\/ -]*"$/));

			push(found, { ...place, remark: common ? true : piece.live ? 'words' : false });
		}

		for (let at = part.from; at < part.to; ) {
			let end = min(line_end(text, at), part.to);
			let start = at + length(match(substr(text, at, min(end - at, 400)), /^[ \t\r]*([:=][ \t\r]*)?/)[0]);
			let line = end + 1;

			while (end > start && ord(text, end - 1) in (piece.live ? [ 32, 9, 13, 44, 93, 125 ] : [ 32, 9, 13, 44 ]))
				end--;

			if (start < end && match(substr(text, start, end - start), /[^] \t,{}[]/))
				push(found, { start, value: start, end, remark: piece.live || length(strings) ? 'words' : false });

			at = line;
		}
	}

	return found;
}

// The places in the file of those in a piece of its comments. Each part is in one
// comment, with the signs of the comments left alone.
function in_comments(content, piece, places) {
	let found = [];
	let next = 0;

	for (let place in sort(places, (a, b) => a.start - b.start)) {
		while (piece.parts[next] && piece.parts[next][1] <= piece.start + place.start)
			next++;

		for (let i = next; i < length(piece.parts) && piece.parts[i][0] < piece.start + place.end; i++) {
			let start = skip_blanks(content, max(piece.parts[i][0], piece.start + place.start));
			let end = min(piece.parts[i][1], piece.start + place.end);

			while (end > start && ord(content, end - 1) in [ 32, 9, 10, 13 ])
				end--;

			if (start < end)
				push(found, { start, value: start, end, remark: place.remark });
		}
	}

	return found;
}

// The text with what "change" makes of the value of each secret member that
// secret_values() does not find, because somebody forgot to quote it, or a
// quote is missing or too many elsewhere, or because it is in a comment.
// "change" gets the value, with the comments in front of one that has no quotes,
// the value alone, and what it is when nobody can tell: a remark (true), a line in
// which some word may be the value ("words"), or the value (false).
//
// Every piece between two quotes is taken for a name. When the text is no JSON
// at all, nobody can tell what is in quotes, and every word with a colon or a
// quote behind it is taken for a name: what is hidden in vain does less harm
// there than what is not. So it is in a comment, which may hold anything. Only
// those who may not change a file get to see such a text.
function replace_loose(content, change) {
	let broken = jsonc.parse(content).error != null;
	let comments = null;
	let next = 0;
	let known = {};
	let seen = { to: 0, at: {} };
	let behind = [];
	let found = [];
	let parts = split(content, '"');
	let at = length(parts[0]);
	let word = index(content, '\\u') < 0 ? SECRET_WORD : ESCAPED_WORD;
	let words = places_of(content, word);

	if (length(words))
		comments = filter(jsonc.tokens(content), token => token.comment);

	// "at" is the place of the quote in front of the piece
	for (let i = 1; comments && i + 1 < length(parts); i++) {
		at += length(parts[i]) + 1;

		if (!secret_member(decoded(parts[i])))
			continue;

		while (next < length(comments) && comments[next].end <= at)
			next++;

		if (next < length(comments) && comments[next].start < at)
			continue;

		push(found, loose_value(content, at + 1, known, broken, broken));

		if (ord(content, skip_comments(content, at + 1, known)) == 58)
			push(found, ...remarked(content, at + 1, seen, behind));
	}

	for (let place in broken ? words : []) {
		if (match(substr(content, place.end, 1), /[A-Za-z0-9._-]/))
			continue;

		let quoted = ord(content, place.end) == 34;
		let from = place.end + length(match(substr(content, place.end, 100), /^[",]*/)[0]);
		let next = quoted ? skip_comments(content, from, known) : from;

		// A comma in place of the colon
		if (quoted && ord(content, next) == 44)
			from = next + length(match(substr(content, next, 100), /^[", \t\r\n]*/)[0]);

		push(found, loose_value(content, from, known, broken, quoted));
	}

	// Nobody can tell what is what in a broken text either.
	if (broken && comments) {
		let whole = { start: 0, text: content, parts: [ [ 0, length(content) ] ], live: true };

		push(found, ...in_comments(content, whole, secrets_in(whole, word)));
	}

	let lists = comments ? [ commented(content, comments) ] : [];

	if (broken && comments)
		push(lists, commented(content, comments_like(content)));

	for (let pieces in lists) {
		let next = 0;

		for (let at in behind) {
			while (pieces[next] && pieces[next].start + length(pieces[next].text) <= at)
				next++;

			if (pieces[next] && pieces[next].start <= at)
				push(found, ...in_comments(content, pieces[next], strings_below(pieces[next].text, at - pieces[next].start)));
		}

		for (let piece in pieces)
			push(found, ...in_comments(content, piece, secrets_in(piece, word)));
	}

	let out = [];
	let done = 0;

	for (let place in sort(filter(found, place => place != null), (a, b) => a.start - b.start || b.end - a.end)) {
		let alone = substr(content, place.value, place.end - place.value);

		if (place.end <= done || match(trim(alone), NO_STRING))
			continue;

		let all = substr(content, place.start, place.end - place.start);
		let made = change(all, alone, place.remark);

		// There may be another one in the comments in front of it.
		if (made == all)
			continue;

		// In front of a slash the stars would end the comment they are in.
		if (ord(made, length(made) - 1) == 42 && ord(content, place.end) == 47)
			made += ' ';

		// One that begins in what was replaced goes along with it.
		if (place.start >= done)
			push(out, substr(content, done, place.start - done), made);

		done = place.end;
	}

	push(out, substr(content, done));

	return join('', out);
}

// The text between its quotes, when it has any
function unquoted(value) {
	return match(value, /^"(.*)"$/)?.[1] ?? replace(value, /^"/, '');
}

// What Kea reads from a string token of the text: its escapes decoded.
function string_value(content, token) {
	let literal = substr(content, token.start, token.end - token.start);

	try {
		return `${json(literal)}`;
	}
	catch (e) {
		return substr(literal, 1, length(literal) - 2);
	}
}

// The secrets of a configuration file, as the places of their values in
// its text: a string token whose value names a secret, ":" and a string
// token, with only blanks and comments between them, as Kea's lexer reads
// them. A name written with escapes ("\u0070assword") is a secret too.
// "tokens" is what jsonc.tokens() made of the text. A string over more than one
// line has no closing quote in fact: see replace_loose().
function secret_values(content, tokens) {
	let list = filter(tokens, token => !token.comment);
	let found = [];

	for (let i = 0; i + 2 < length(list); i++)
		if (list[i].string && list[i + 1].char == 58 && list[i + 2].string &&
		    secret_member(string_value(content, list[i])) &&
		    index(substr(content, list[i + 2].start, list[i + 2].end - list[i + 2].start), '\n') < 0)
			push(found, list[i + 2]);

	return found;
}

// A member written out in a comment: its name, the space around the colon,
// the value, and the colon that says that this is the name of the next one.
const COMMENTED_MEMBER = /"([^"\r\n]+)"([ \t\r\n]*):([ \t\r\n]*)"((\\.|[^"\\\r\n])*)"([ \t\r\n\/*#]*[:=])?/g;

// The comments of a configuration file that write out a secret member, as
// { start, end, text, held }: "text" is the comment with the value of each
// such member replaced by MASK, "held" whether one of them is MASK already.
function secret_comments(content, tokens) {
	let found = [];

	for (let token in tokens) {
		if (!token.comment)
			continue;

		let secrets = 0;
		let held = false;
		let text = replace(substr(content, token.start, token.end - token.start), COMMENTED_MEMBER,
			(all, name, before, after, value, last, colon) => {
				// The value is further on then: replace_loose() looks there.
				if (colon || !secret_member(decoded(name)))
					return all;

				secrets++;

				if (value == MASK)
					held = true;

				return sprintf('"%s"%s:%s"%s"', name, before, after, MASK);
			});

		if (secrets > 0)
			push(found, { start: token.start, end: token.end, text, held });
	}

	return found;
}

// The text of a configuration file with the value of every secret member
// replaced by MASK: { content, masked }, "masked" counting the values. The
// text keeps its comments and layout; only string values are replaced,
// also those of secret members written out in comments.
export function mask_secrets(content) {
	let text = `${content ?? ''}`;
	let tokens = jsonc.tokens(text);
	let values = secret_values(text, tokens);
	let places = secret_comments(text, tokens);
	let out = [];
	let at = 0;

	for (let token in values)
		push(places, { start: token.start, end: token.end, text: '"' + MASK + '"' });

	for (let place in sort(places, (a, b) => a.start - b.start)) {
		push(out, substr(text, at, place.start - at), place.text);
		at = place.end;
	}

	push(out, substr(text, at));

	let result = join('', out);
	let urls = length(match(result, URL_PASSWORD) ?? []);
	let bare = 0;

	if (urls)
		result = replace(result, URL_PASSWORD, '$1' + MASK + '@');

	result = replace_loose(result, (all, value) => {
		if (trim(unquoted(value)) == MASK)
			return all;

		bare++;

		return match(value, /^".*"$/) ? '"' + MASK + '"' : MASK + (match(substr(value, -20), /[ \t]+$/)?.[0] ?? '');
	});

	return { content: result, masked: length(values) + urls + bare };
};

// Whether a secret member of the text, also one written out in a comment,
// has MASK as its value.
function holds_mask(content) {
	let tokens = jsonc.tokens(content);

	for (let token in secret_values(content, tokens))
		if (string_value(content, token) == MASK)
			return true;

	for (let comment in secret_comments(content, tokens))
		if (comment.held)
			return true;

	for (let found in (match(content, URL_PASSWORD) ?? []))
		if (found[2] == MASK)
			return true;

	// In a comment this is no error of the syntax
	let held = false;

	replace_loose(content, (all, value) => {
		held = held || trim(unquoted(value)) == MASK;

		return all;
	});

	if (held || index(content, MASK) < 0)
		return held;

	// The name of a secret can be gone as well, but never the first one of the
	// comments that belong together. Stars beside a slash are the frame of a comment.
	let word = index(content, '\\u') < 0 ? SECRET_WORD : ESCAPED_WORD;

	return length(filter(commented(content, filter(tokens, token => token.comment)), piece => {
		let first = filter(places_of(piece.text, word), name => ord(piece.text, name.end) == 34)[0];

		return first && match(substr(content, piece.start + first.end, length(piece.text) - first.end), /[^*\/]\*{8}([^*\/]|$)/);
	})) > 0;
}

// The values of the secrets of a configuration text, as written between
// their quotes and as Kea reads them. An error of Kea's lexer quotes a
// string as it is written ("Bad escape in ..."), other messages as read.
function secret_texts(content) {
	let found = [];

	for (let token in secret_values(content, jsonc.tokens(content))) {
		push(found, substr(content, token.start + 1, max(0, token.end - token.start - 2)));
		push(found, string_value(content, token));

		// Without its closing quote it goes on into the next members.
		push(found, match(substr(content, token.start + 1, 200), /^[^" \t\r\n,{}]*/)[0]);
	}

	// Whether a word can hardly be one of a language, or of what Kea says of itself
	let made_up = word => match(word, /[0-9]|.[A-Z]/) && !match(word, /:\/\/|^[0-9.]{1,5}$/);

	replace_loose(content, (all, value, remark) => {
		// Kea does not quote what somebody noted.
		if (remark === true)
			return all;

		let quoted = substr(value, 0, 1) == '"';

		value = trim(unquoted(value));

		if (!remark || made_up(value) || (quoted && length(value) > 2 && index(value, '://') < 0))
			push(found, value);

		// It may be more than the value, or begin before it: so each word of
		// it, too. A short one may be any word of the text to hide it in.
		let words = remark == null ? replace(value, /[ \t](\/\/|#).*$/, '') :
			remark ? replace(value, /[A-Za-z]+:\/\/[^ \t"]*/g, ' ') : value;

		words = filter(split(words, remark === false ? /[ \t",:={}\/]+/ : /[ \t",:={}]+/), word => word != '');

		for (let i, word in words) {
			let plain = match(word, /[A-Za-z0-9_.-]+/)?.[0];

			if (plain != null && (!i || length(plain) > 3) && !secret_member(plain) &&
			    (!remark || made_up(plain)) && !match(plain, /^(null|true|false|https?)$/))
				push(found, word, plain);
		}

		return all;
	});

	for (let url in (match(content, URL_PASSWORD) ?? []))
		push(found, url[2]);

	return found;
}

// A text from Kea, its check or its log, with every value of a secret of
// the files Kea may read (those in the configuration directory that can be
// included) replaced by MASK. What Kea quotes there, a user with read
// access must not see either. "content" is a configuration the text is
// about and that is in none of the files.
export function mask_known(ctx, text, content) {
	if (type(text) != 'string' || text == '')
		return text;

	text = replace(text, URL_PASSWORD, '$1' + MASK + '@');

	let secrets = secret_texts(content ?? '');

	for (let entry in (fs.lsdir(ctx.conf_dir) ?? [])) {
		let file = ctx.conf_dir + '/' + entry;

		if (match(entry, /\.(json|conf)$/) && fs.lstat(file)?.type == 'file')
			for (let secret in secret_texts(fs.readfile(file) ?? ''))
				push(secrets, secret);
	}

	// The longest first, so that a secret that holds another one goes whole.
	// What was replaced is not looked at again: a secret may be "*".
	let parts = [ text ];

	for (let secret in sort(uniq(filter(secrets, s => s != '' && s != MASK)), (a, b) => length(b) - length(a))) {
		let next = [];

		for (let part in parts) {
			if (part == null) {
				push(next, null);
				continue;
			}

			for (let i, piece in split(part, secret))
				push(next, ...(i ? [ null, piece ] : [ piece ]));
		}

		parts = next;
	}

	return join('', map(parts, part => part ?? MASK));
};

// ---- checking and reading the files -----------------------------------------

export function validate_all(ctx) {
	let result = {};

	for (let name in CONFIG_ORDER) {
		let file = path(ctx, name);
		let bin = binary(ctx, name);
		let installed = !!fs.access(bin, 'x');
		let exists = is_file(file);
		let check = (installed && exists) ?
			validate_file(ctx, name, file) :
			{ valid: false, output: 'binary or config file is missing' };

		// A method for readers: what Kea quotes from the files is masked.
		result[name] = {
			config: file,
			installed,
			exists,
			valid: check.valid,
			output: mask_known(ctx, check.output),
			warnings: check.valid ? warnings(ctx, name, fs.readfile(file)) : []
		};
	}

	return result;
};

export function list(ctx) {
	return map(CONFIG_ORDER, name => {
		let file = path(ctx, name);
		let st = fs.stat(file);

		return {
			name,
			title: CONFIGS[name].title,
			path: file,
			exists: st?.type == 'file',
			size: st?.type == 'file' ? st.size : 0
		};
	});
};

export function read(ctx, name) {
	if (!CONFIGS[name])
		return { result: false, error: 'invalid config name' };

	let file = path(ctx, name);

	if (!is_file(file))
		return { result: false, error: 'config file does not exist', path: file };

	// Taken before the text: at worst it is too old, and a save is refused
	// that would have been good.
	let base = revision(file);
	let content = fs.readfile(file);

	if (content == null || !base)
		return { result: false, error: 'failed to read the config file', path: file };

	let check = validate_file(ctx, name, file);

	return {
		result: true,
		name,
		path: file,
		content,
		revision: base,
		valid: check.valid,
		validation: check.output,
		warnings: check.valid ? warnings(ctx, name, content) : []
	};
};

// What read() returns to a user who may read the Kea pages but not change
// them: the same, with the secrets masked, also in the output of Kea's
// check.
export function read_masked(ctx, name) {
	let reply = read(ctx, name);

	if (reply.result) {
		let masked = mask_secrets(reply.content);

		reply.content = masked.content;
		reply.masked = masked.masked;
		// A reader must not get a digest of the original secret values.
		delete reply.revision;
		reply.validation = mask_known(ctx, reply.validation);
	}

	return reply;
};

// Why a text must not be written, or null. Checked before Kea sees the
// text, because Kea's own check runs as root and reports what it found:
//
// - An include directive makes Kea read another file, and its errors give
//   away what that file holds. Only a file directly in the configuration
//   directory, named *.json or *.conf, may be included; Kea's own files
//   there are readable through the pages anyway, its API password is not.
//   A link is refused wherever it points, also one that points nowhere.
// - The run_script hook looks at the file it is given before it checks the
//   directory, so its error says whether a path exists. Only a script in
//   ctx.scripts_dir is passed on.
// - A secret that a reader got masked must not be written back as MASK.
//
// Kea's lexer takes "<?" for the start of a directive and allows blanks and
// line ends around "include" and the file name: "<? include \"x\" ?>". Every
// "<?" of the text is checked as one, also within a string or a comment,
// so that no way of writing a directive is missed.
const DIRECTIVE = /^<\?[ \t\r\n]*include[ \t\r\n]*"([^"\n]*)"[ \t\r\n]*\?>/;

// The text with every "\uXXXX" escape decoded, for a search in a text that
// is not JSON, so that an escape cannot hide a name.
function unescape(content) {
	return replace(content, /\\u([0-9A-Fa-f]{4})/g, (all, code) => chr(hex(code)));
}

export function forbidden(ctx, name, content) {
	let at = 0;

	for (let start = index(content, '<?'); start >= 0; start = index(substr(content, at), '<?')) {
		start += at;

		let directive = match(substr(content, start), DIRECTIVE);
		let file = directive?.[1];

		if (!file)
			return 'an include directive that the application cannot read';

		let base = match(file, /^\/(.*)\/([A-Za-z0-9_][A-Za-z0-9._-]*\.(json|conf))$/);

		let kind = fs.lstat(file)?.type;

		if (!base || '/' + base[1] != ctx.conf_dir || (kind != null && kind != 'file'))
			return sprintf('the include of %s: only a *.json or *.conf file directly in %s can be included', file, ctx.conf_dir);

		at = start + length(directive[0]);
	}

	let parsed = jsonc.parse(content);
	let root = type(parsed.config) == 'object' ? parsed.config[CONFIGS[name]?.root] : null;

	if (parsed.error && index(unescape(content), 'libdhcp_run_script') >= 0)
		return 'the run_script hook in a file the application cannot read';

	for (let hook in (type(root?.['hooks-libraries']) == 'array' ? root['hooks-libraries'] : [])) {
		// Kea trims blanks, tabs and line ends off the path of a library
		// (PathChecker::validatePath()), and so does this check.
		if (type(hook) != 'object' || !match(trim(`${hook.library ?? ''}`, ' \t\r\n'), /(^|\/)libdhcp_run_script\.so$/))
			continue;

		let script = hook.parameters?.name;

		if (type(script) != 'string' || index(script, ctx.scripts_dir + '/') != 0 ||
		    match(script, /(^|\/)\.\.?(\/|$)/) || index(substr(script, length(ctx.scripts_dir) + 1), '/') >= 0)
			return sprintf('the script of the run_script hook: Kea runs scripts from %s only', ctx.scripts_dir);
	}

	if (holds_mask(content))
		return 'a secret in this text is masked; open the page with write access to change the file';

	return null;
};

// ---- backups ---------------------------------------------------------------
//
// Backups are <backup_dir>/<config basename>.<id>.conf. The id is a UTC
// timestamp; "_N" is appended when several backups fall into one second.

const BACKUP_ID = /^([0-9]{8}T[0-9]{6}Z)(_([0-9]+))?$/;

export function valid_backup_id(id) {
	return type(id) == 'string' && match(id, BACKUP_ID) != null;
};

function backup_base(name) {
	return replace(CONFIGS[name].file, /\.conf$/, '');
}

function backup_path(ctx, name, id) {
	return ctx.backup_dir + '/' + backup_base(name) + '.' + id + '.conf';
}

function timestamp(ctx) {
	let t = gmtime(ctx.clock ? ctx.clock() : time());

	return sprintf('%04d%02d%02dT%02d%02d%02dZ', t.year, t.mon, t.mday, t.hour, t.min, t.sec);
}

// Newest first: by timestamp, then by the sequence number within a second.
function newest_first(a, b) {
	let ma = match(a, BACKUP_ID);
	let mb = match(b, BACKUP_ID);

	if (ma[1] != mb[1])
		return ma[1] < mb[1] ? 1 : -1;

	return +(mb[3] ?? 1) - +(ma[3] ?? 1);
}

function backup_ids(ctx, name) {
	let prefix = backup_base(name) + '.';
	let ids = [];

	for (let entry in (fs.lsdir(ctx.backup_dir) ?? [])) {
		if (index(entry, prefix) != 0 || substr(entry, -5) != '.conf')
			continue;

		let id = substr(entry, length(prefix), length(entry) - length(prefix) - 5);

		if (valid_backup_id(id))
			push(ids, id);
	}

	return sort(ids, newest_first);
}

// The backups that stay however old they get: { NAME: [ ID ] }. A note on
// the pages leads to them, see pairing.uc.
function kept_file(ctx) {
	return ctx.backup_dir + '/.kept';
}

function kept_backups(ctx) {
	let kept = null;

	try {
		kept = json(fs.readfile(kept_file(ctx)) ?? '');
	}
	catch (e) {
	}

	return type(kept) == 'object' ? kept : {};
}

export function keep_backups(ctx, kept) {
	let content = sprintf('%J\n', kept);

	if (sprintf('%J\n', kept_backups(ctx)) == content)
		return true;

	let file = kept_file(ctx);

	if (!length(kept))
		return fs.unlink(file);

	if (write_private(file + '.new', content) && fs.rename(file + '.new', file))
		return true;

	fs.unlink(file + '.new');
	return false;
};

// Called under the configuration lock before a trial releases it.
export function pin_backup(ctx, name, id) {
	let kept = kept_backups(ctx);

	kept[name] = uniq([ ...(kept[name] ?? []), id ]);

	return keep_backups(ctx, kept);
};

// Put a text into the backup directory as a former version of a file and drop
// the oldest backups beyond ctx.backup_keep. Returns the backup id, or null on
// failure.
export function keep_text(ctx, name, content) {
	if (!mkdir_p(ctx.backup_dir, 0o700))
		return null;

	fs.chmod(ctx.backup_dir, 0o700);

	// Continue the sequence of this second instead of taking the first free
	// number: pruning removes the low numbers, and reusing them would make
	// the newest backup sort as the oldest.
	let stamp = timestamp(ctx);
	let last = 0;

	for (let existing in backup_ids(ctx, name)) {
		let m = match(existing, BACKUP_ID);

		if (m[1] == stamp)
			last = max(last, +(m[3] ?? 1));
	}

	let id = last ? stamp + '_' + (last + 1) : stamp;

	if (!write_private(backup_path(ctx, name, id), content))
		return null;

	let kept = kept_backups(ctx)[name] ?? [];
	// A clock correction can put this backup behind every earlier one.
	let ids = filter(backup_ids(ctx, name), old => old != id && !(old in kept));

	for (let i = max(0, ctx.backup_keep - 1); i < length(ids); i++)
		fs.unlink(backup_path(ctx, name, ids[i]));

	return id;
};

// The same with the present file. Returns '' when there is none.
export function backup(ctx, name) {
	let file = path(ctx, name);

	if (!is_file(file))
		return '';

	let content = fs.readfile(file);

	return content != null ? keep_text(ctx, name, content) : null;
};

export function list_backups(ctx, name) {
	if (!CONFIGS[name])
		return { result: false, error: 'invalid config name' };

	return {
		result: true,
		name,
		items: map(backup_ids(ctx, name), id => ({
			id,
			size: fs.stat(backup_path(ctx, name, id))?.size ?? 0
		}))
	};
};

// The lock around every change of a Kea configuration file.
//
// The files have two writers since the import command: the backend inside
// rpcd, which handles one call at a time, and that command, run from a
// shell by another package. Both read a file, change it, check it with the
// Kea binary and put it in place under the same temporary name, which
// takes a second or two; two at once would lose a change.
//
// locked() runs fn while it holds an exclusive lock on ctx.lock_file and
// returns what fn returns. A call from inside fn runs at once: the lock
// belongs to the process. It waits for another holder up to ctx.lock_wait
// milliseconds and then gives up without running fn. The lock is the
// kernel's (flock): it goes with the process that held it, also when that
// process dies.
let lock_depth = 0;

function run_locked(fn) {
	let result = null;
	let failure = null;

	lock_depth++;

	try {
		result = fn();
	}
	catch (e) {
		failure = e;
	}

	lock_depth--;

	if (failure)
		die(failure?.message ?? failure);

	return result;
}

export function locked(ctx, fn) {
	if (lock_depth > 0)
		return run_locked(fn);

	// The lock file is kept in a directory of its own that only its owner
	// can change: in a directory anyone can write to, such as /var/lock,
	// another user could take the lock first or put a pipe in its place,
	// and every change would wait for them.
	let dir = fs.dirname(ctx.lock_file);

	mkdir_p(dir, 0o700);

	let kind = fs.lstat(dir);

	if (kind?.type != 'directory' || (kind.mode & 0o022) != 0)
		return { result: false, error: 'the lock directory ' + dir + ' is not a directory only its owner can change' };

	let handle = fs.open(ctx.lock_file, 'a');

	if (!handle)
		return { result: false, error: 'cannot open the lock file ' + ctx.lock_file };

	for (let waited = 0; !handle.lock('xn'); waited += 100) {
		if (waited >= ctx.lock_wait) {
			handle.close();
			return { result: false, error: 'another change of the Kea configuration is in progress' };
		}

		sleep(100);
	}

	let result = null;
	let failure = null;

	try {
		result = run_locked(fn);
	}
	catch (e) {
		failure = e;
	}

	handle.lock('u');
	handle.close();

	if (failure)
		die(failure?.message ?? failure);

	return result;
};

// Validate content without touching the config file. Returns
// { valid, output }. Under the lock, because the temporary file has one name
// for everybody who checks: rpcd, the import and the service for a pair.
export function check(ctx, name, content) {
	if (!CONFIGS[name] || type(content) != 'string')
		return { valid: false, output: 'invalid config name or content' };

	let done = locked(ctx, () => {
		let tmp = path(ctx, name) + '.luci-check';

		mkdir_p(ctx.conf_dir, 0o755);

		if (!write_private(tmp, content)) {
			fs.unlink(tmp);
			return { valid: false, output: 'failed to write temporary config' };
		}

		let result = validate_file(ctx, name, tmp);

		fs.unlink(tmp);

		return result;
	});

	return done.valid == null ? { valid: false, output: done.error } : done;
};

function save_unlocked(ctx, name, content, base, prepare) {
	if (!CONFIGS[name])
		return { result: false, error: 'invalid config name' };

	if (type(content) != 'string')
		return { result: false, error: 'invalid config content' };

	let refused = forbidden(ctx, name, content);

	if (refused)
		return { result: false, error: 'refused: ' + refused };

	let file = path(ctx, name);
	let tmp = file + '.luci-tmp';

	mkdir_p(ctx.conf_dir, 0o755);

	if (!write_private(tmp, content)) {
		fs.unlink(tmp);
		return { result: false, error: 'failed to write temporary config' };
	}

	let check = validate_file(ctx, name, tmp);

	if (!check.valid) {
		fs.unlink(tmp);
		return { result: false, error: 'validation failed', validation: check.output };
	}

	let id = backup(ctx, name);

	if (id == null) {
		fs.unlink(tmp);
		return { result: false, error: 'failed to back up the current config' };
	}

	// The temporary inode and its contents survive rename. Let pairing
	// journal that exact revision before the replacement can become live.
	let written = revision(tmp);

	if (!written || (prepare && !prepare(id, written))) {
		fs.unlink(tmp);
		return { result: false, error: 'failed to prepare config replacement' };
	}

	if (base != null && revision(file) != base) {
		fs.unlink(tmp);
		return { result: false, error: 'the file was changed meanwhile', changed: true };
	}

	if (!fs.rename(tmp, file)) {
		fs.unlink(tmp);
		return { result: false, error: 'failed to replace config' };
	}

	return {
		result: true,
		path: file,
		backup: id,
		revision: written,
		validation: check.output,
		warnings: warnings(ctx, name, content)
	};
}

// Validate new content, back up the current file and replace it. The file
// is never replaced by content the Kea binary rejects.
//
// "base" is the revision of the file the content was made from, as read()
// gave it. When the file is another one by now, nothing is saved: on a node
// of a pair an edit of the partner may have come in while a page was open,
// and the content would undo it. Without a base that is not looked at.
export function save(ctx, name, content, base, prepare) {
	return locked(ctx, () => {
		if (type(base) == 'string' && base != '' && CONFIGS[name] && revision(path(ctx, name)) != base)
			return { result: false, error: 'the file was changed meanwhile', changed: true };

		return save_unlocked(ctx, name, content, base != '' || prepare ? base : null, prepare);
	});
};

function restore_unlocked(ctx, name, id, base, prepare) {
	if (!CONFIGS[name])
		return { result: false, error: 'invalid config name' };

	if (!valid_backup_id(id))
		return { result: false, error: 'invalid backup id' };

	let source = backup_path(ctx, name, id);

	if (!is_file(source))
		return { result: false, error: 'backup does not exist' };

	let content = fs.readfile(source);

	if (content == null)
		return { result: false, error: 'failed to read the backup' };

	// save() validates the content and backs up the current file first, so
	// a restore can itself be undone.
	let saved = save(ctx, name, content, base, prepare);

	if (!saved.result) {
		if (saved.error == 'validation failed')
			saved.error = 'backup failed validation';

		return saved;
	}

	return {
		result: true,
		path: saved.path,
		restored: id,
		backup: saved.backup,
		warnings: saved.warnings
	};
}

export function restore(ctx, name, id, base, prepare) {
	return locked(ctx, () => restore_unlocked(ctx, name, id, base, prepare));
};
