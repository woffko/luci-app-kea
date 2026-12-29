// SPDX-License-Identifier: Apache-2.0

'use strict';

import * as fs from 'fs';
import { NUL, match_line, match_start, one_line, without_nul } from 'luci.kea.expr';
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
		if (type(hook) != 'object' || !match_line(hook.library, /(^|\/)libdhcp_ha\.so$/))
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
		let m = match_line(peer.url, /^[a-z]+:\/\/(\[[^\]]*\]|[^\/:]*)(:([0-9]*))?(\/.*)?$/);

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

// The value that stands for a secret in what a user with read access gets, and
// the text that stands for a comment.
export const MASK = '********';
export const HIDDEN = '[hidden]';

// Members whose value is a secret: all with "password" or "secret" in the name
// (the TSIG keys of kea-dhcp-ddns, the clients of the control agent, the peers of
// high availability, database connections). A name ending in "-file" is a path and
// stays. Kea knows neither "_password" nor "Password", and quotes them when it says so.
function secret_member(name) {
	name = one_line(name);

	return match(name, /password|secret/i) != null && !match(name, /-file$/i);
}

// The passwords of the URLs in a string: [ { at, size } ]. Kea takes none there and
// quotes the URL when it refuses it. There may be anything in one that somebody wrote:
// a slash makes no good URL, and only a number in front of it is a port. The name of
// the user may be an address of e-mail. An address in brackets is none when a port at
// most stands between it and a slash, or when there is no colon behind it.
//
// A text may have thousands of URLs, so what is behind each is not taken as a whole:
// up to its slash first, then to the end of its word, and to the last "@" of the text
// only when it is not in these. There is no URL left to look at after that.
function url_passwords(value) {
	let text = one_line(value);
	let parts = split(text, '://');
	let last = rindex(text, '@');
	let found = [];
	let at = 0, done = 0;
	let words = split(replace(text, /[\t\r]/g, ' '), ' ');
	let word = 0, word_end = length(words[0]);

	for (let i = 1; i < length(parts); i++) {
		at += length(parts[i - 1]) + 3;

		if (at > last)
			break;

		if (at < done)
			continue;

		// The colon behind the name may be the one of the next "://".
		let part = parts[i] + (i + 1 < length(parts) ? ':' : '');
		let user = match(part, /^[^\/:]*:/)?.[0];

		if (user == null || match(part, /^\[[0-9A-Fa-f:.]*(%[^]\/]*)?\]((:[0-9]+)?(\/|$)|[ \t\r][^:]*$)/))
			continue;

		let start = at + length(user);
		let behind = substr(part, length(user));

		if (match(behind, /^[0-9]+\//))
			continue;

		while (word_end < start)
			word_end += 1 + length(words[++word]);

		let size = max(length(match(behind, /^([^\/]+)@/)?.[1] ?? ''),
			length(match(substr(text, start, word_end - start), /^(([^0-9]|[0-9]+[^0-9\/]).*)@/)?.[1] ?? '')) ||
			length(match(substr(text, start), /^(([^0-9]|[0-9]+[^0-9\/]).*)@/)?.[1] ?? '');

		if (size) {
			push(found, { at: start, size });
			done = start + size;
		}
	}

	return found;
}

// A string with MASK in these places
function with_mask(value, places) {
	let shown = '';
	let at = 0;

	for (let place in places) {
		shown += substr(value, at, place.at - at) + MASK;
		at = place.at + place.size;
	}

	return shown + substr(value, at);
}

// A text that is no string of JSON with the passwords of its URLs masked. Nobody can
// tell where a URL ends in it but by a blank or a quote.
function mask_urls(text) {
	return replace(without_nul(text), /[^ \t\r\n"]*:\/\/[^ \t\r\n"]*@/g, word => with_mask(word, url_passwords(word)));
}

// The text with every "\uXXXX" escape decoded, for a search in a text that
// is not JSON, so that an escape cannot hide a name. One of a line break is no line
// break: the string goes on in the same line.
function unescape(content) {
	let text = without_nul(content);

	return index(text, '\\u') < 0 ? text :
		replace(text, /\\u([0-9A-Fa-f]{4})/g, (all, code) => hex(code) < 32 ? NUL : chr(hex(code)));
}

// The same with every "\/" as the slash it is, to look for a URL
function unescaped(content) {
	return replace(unescape(content), /\\\//g, '/');
}

// Whether there may be a secret in a text at all: something in it is called one,
// wherever that stands. null when only its tokens tell, see taken_apart(): a URL may
// have a password, by an "@" behind it, or the name of a secret stands in another file.
function tells_of_secrets(content) {
	let plain = unescaped(content);

	if (match(plain, /password|secret/i))
		return true;

	return index(plain, '<?') >= 0 || (index(plain, '@') >= 0 && match(plain, /:\/\/[^\n]*:[^\n]*@/)) ? null : false;
}

// A token as it is written. One of an included file has the text of that.
function written(content, token) {
	return substr(token.text ?? content, token.start, (token.end ?? token.start + 1) - token.start);
}

// What Kea reads from a string with its quotes: its escapes decoded
function decoded(literal) {
	try {
		return `${json(literal)}`;
	}
	catch (e) {
		return substr(literal, 1, length(literal) - 2);
	}
}

const DIGITS = [ '0', '1', '2', '3', '4', '5', '6', '7', '8', '9' ];

// "<?include "FILE"?>", which has Kea read another file at this place
const DIRECTIVE = /^<\?[ \t\r\n]*include[ \t\r\n]*"([^"\n]*)"[ \t\r\n]*\?>/;

// The tokens of a text that say something to Kea, without the comments, and every
// include directive as one: { start, end, file }. What looks like one and is not known
// here stays a "<", which is nowhere in order.
function read_tokens(content, tokens) {
	let list = [];

	for (let i = 0; i < length(tokens); i++) {
		let token = tokens[i];

		if (token.comment)
			continue;

		let directive = token.char == 60 ? match_start(substr(content, token.start, 4096), DIRECTIVE) : null;
		let end = directive ? token.start + length(directive[0]) : 0;
		let last = i;

		while (last + 1 < length(tokens) && tokens[last + 1].start < end)
			last++;

		// Kea knows no escapes in the name of the file: to it the name ends at a quote
		// with a backslash in front of it, and here the string goes on.
		if (!directive || (tokens[last].end ?? 0) > end) {
			push(list, token);
			continue;
		}

		push(list, { start: token.start, end, file: directive[1] });
		i = last;
	}

	return list;
}

// Kea goes eleven files deep. The others are limits of this application.
const MAX_DEPTH = 11, MAX_FILES = 1000, MAX_INCLUDED = 8 * 1024 * 1024;

// A file from this size on is not split into its tokens when it need not be: that
// takes a second for half a megabyte, and a list of reservations may be as long.
const LARGE = 4096;

// Whether the strings in these lines are some to Kea as well. The JSON reader of ucode
// also takes one in single quotes, and one with a control character in it, such as the
// end of the line. There is no other comment in the lines than one with "//".
function plain_strings(lines) {
	for (let line in lines) {
		if (index(line, '"') < 0 && index(line, "'") < 0)
			continue;

		// Every other piece between the quotes is inside of a string.
		let pieces = split(index(line, '\\') < 0 ? line : replace(line, /\\./g, ''), '"');
		let commented = false;

		for (let i, piece in pieces) {
			if (i % 2) {
				if (match(piece, /[[:cntrl:]]/))
					return false;

				continue;
			}

			let comment = index(piece, '//');

			if (index(comment < 0 ? piece : substr(piece, 0, comment), "'") >= 0)
				return false;

			if (comment >= 0) {
				commented = true;
				break;
			}
		}

		if (!commented && length(pieces) % 2 == 0)
			return false;
	}

	return true;
}

// What a large text without the name of a secret is as a whole, in a few tokens: a
// value, or the inside of a list or an object. null when that has to be looked at. This
// is not for a text that is a secret itself, by a name in the file that includes it.
function outline(text) {
	if (length(text) < LARGE || tells_of_secrets(text) !== false || index(text, '/*') >= 0 || index(text, '\0') >= 0)
		return null;

	// The JSON reader knows no "#".
	let lines = filter(split(text, '\n'), line => substr(ltrim(line), 0, 1) != '#');

	if (!plain_strings(lines))
		return null;

	let plain = join('\n', lines);

	let reads = whole => {
		try {
			json(whole);
			return true;
		}
		catch (e) {
			return false;
		}
	};

	if (reads(plain))
		return '0';

	// Something behind it goes only behind a comma, or when there is nothing in it.
	let members = reads(`{${plain}\n"name": 0}`), items = reads(`[${plain}\n0]`);

	if (members || items)
		return members && items ? '' : (members ? '"name": 0,' : '0,');

	if (reads(`{${plain}\n}`))
		return '"name": 0';

	if (reads(`[${plain}\n]`))
		return '0';

	return null;
}

// The tokens that Kea reads: those of an included file stand in the place of the
// directive, each with the "text" it is of. A piece of a file may make a password of what
// stands behind the directive, and nothing in the text itself tells. The directive
// of a file that is not there stays. Kea refuses the whole then. A token of an outline()
// has the name of the file as "outline", and there is none for those in "whole".
function joined(list, whole, within) {
	if (!length(filter(list, token => token.file != null)))
		return list;

	let out = [];

	within ??= { depth: 0, files: 0, read: {} };

	for (let token in list) {
		let stat = token.file != null ? fs.stat(token.file) : null;

		if (stat?.type != 'file') {
			push(out, token);
			continue;
		}

		if (within.depth >= MAX_DEPTH || ++within.files > MAX_FILES || stat.size > MAX_INCLUDED) {
			push(out, { char: 60, start: 0, text: '<' });
			continue;
		}

		let inside = within.read[token.file];

		if (!inside) {
			let text = fs.readfile(token.file) ?? '';
			let short = whole?.[token.file] ? null : outline(text);

			text = short ?? text;
			inside = within.read[token.file] = read_tokens(text, jsonc.tokens(text));

			for (let inner in inside) {
				inner.text = text;
				inner.outline = short != null ? token.file : null;
			}
		}

		within.depth++;
		push(out, ...joined(inside, whole, within));

		within.depth--;
	}

	return out;
}

// Whether a token ends what is around it: ",", "]" or "}", or the text
function ends(token) {
	return !token || token.char in [ 44, 93, 125 ];
}

// Whether what Kea reads is JSON with comments in just the way its tokens split it, so
// that nobody can take a string or a comment for something else. The JSON reader
// of ucode alone does not tell: it takes a string in single quotes, and one that
// goes on over the end of the line. On the other hand Kea takes more than it: an
// include directive, several commas in a row, ".5" and "+.5". A file to be included
// may be the inside of a list or an object.
function in_order(content, list) {
	let out = [];
	let last = null;

	for (let i, token in list) {
		// Of a file that is not there: a value, members, or nothing. The text around it is
		// looked at as if it were not there.
		if (token.file != null) {
			if (last == ':' && ends(list[i + 1]))
				push(out, last = '0');

			continue;
		}

		if (!token.string) {
			let sign = chr(token.char);

			if (index('{}[]:,0123456789+-.eEtrufalsn', sign) < 0)
				return false;

			if (sign == ',' && last in [ ',', '{', '[', null ])
				continue;

			if (sign == '+' && last in [ ':', ',', '[', null ])
				continue;

			if (sign == '.' && !(last in DIGITS))
				push(out, '0');

			push(out, last = sign);
			continue;
		}

		let literal = written(content, token);

		if (match(without_nul(literal), /[\r\n]/))
			return false;

		push(out, literal);
		last = '"';
	}

	if (last == ',')
		pop(out);

	let text = join('', out);

	for (let whole in [ text, `{${text}}`, `[${text}]` ]) {
		try {
			json(whole);
			return true;
		}
		catch (e) {
			continue;
		}
	}

	return false;
}

// The values of the secret members of a text, as Kea's lexer reads it: { first, last },
// their tokens in the list of joined(), and { start, end } in the text itself. When
// all of one stands in an included file it is "elsewhere", and one that begins in one
// text and ends in another is "torn".
//
// A comment may be between the name, its colon and the value, and the name may be
// written with escapes. With the directive of a file that is not there next to them the
// name may be another one in truth, so that counts as one. A list or an object counts as
// a whole. null, true and false are none.
function secret_values(content, list) {
	let found = [];
	let names = {};

	for (let i = 0; i + 2 < length(list); i++) {
		if (!list[i].string)
			continue;

		let next = i + 1;

		while (list[next]?.file != null)
			next++;

		if (list[next]?.char != 58)
			continue;

		next++;

		while (list[next]?.file != null)
			next++;

		if (ends(list[next]))
			continue;

		// A large file has ten thousands of names, and few different ones.
		let literal = written(content, list[i]);

		if (!(names[without_nul(literal)] ??= secret_member(decoded(literal))) && next == i + 2)
			continue;

		let last = next;
		let depth = 0;

		// Up to the end of the list or the object, or of the bare word
		while (!list[next].string && last < length(list)) {
			let char = list[last].char;

			if (char in [ 91, 123 ])
				depth++;
			else if (char in [ 93, 125 ])
				depth--;

			if (depth < 0 || (!depth && char == 44)) {
				last--;
				break;
			}

			if ((!depth && char in [ 93, 125 ]) || last + 1 == length(list))
				break;

			last++;
		}

		if (last - next < 5 && join('', map(slice(list, next, last + 1), token => written(content, token))) in [ 'null', 'true', 'false' ])
			continue;

		let place = { first: next, last };
		let of_file = filter([ list[next], list[last] ], token => token.text != null);

		if (!length(of_file))
			place = { ...place, start: list[next].start, end: list[last].end ?? list[last].start + 1 };
		else if (length(filter(slice(list, next, last + 1), token => token.text == null)))
			place.torn = true;
		else
			place.elsewhere = true;

		push(found, place);
	}

	return found;
}

// The strings of a text with a password in a URL, as { start, end, text, value, places }:
// "value" is what Kea reads, and "places" where the passwords are in it. One of an
// included file has the "text" of that.
function secret_urls(content, tokens) {
	let found = [];

	for (let token in tokens) {
		if (!token.string)
			continue;

		let literal = written(content, token);

		if (index(literal, '@') < 0 && index(literal, '\\u') < 0)
			continue;

		let value = decoded(literal);
		let places = url_passwords(value);

		if (length(places))
			push(found, { start: token.start, end: token.end, text: token.text, value, places });
	}

	return found;
}

// The first tokens of what a configuration has for the file of a TSIG key
function secret_file_values(content, list) {
	let found = [];

	for (let i = 0; i + 2 < length(list); i++)
		if (list[i].string && list[i + 1].char == 58 && decoded(written(content, list[i])) == 'secret-file')
			push(found, list[i + 2]);

	return found;
}

// The files that a configuration names for the key of a TSIG key
function secret_files(content, list) {
	return map(filter(secret_file_values(content, list), token => token.string), token => decoded(written(content, token)));
}

// The tokens that Kea reads, and the secret values among them. A large file that stands
// where a secret does has to be looked at, whatever it says itself.
function with_secrets(content, tokens) {
	let whole = {};

	while (true) {
		let list = joined(tokens, whole);
		let secrets = secret_values(content, list);
		let more = secret_file_values(content, list);

		for (let place in secrets)
			push(more, ...slice(list, place.first, place.last + 1));

		more = filter(more, token => token.outline != null);

		if (!length(more))
			return { list, secrets };

		for (let token in more)
			whole[token.outline] = true;
	}
}

// A text and, when it tells of secrets, its tokens, those that Kea reads, the secret
// values and URLs among them, and whether it is in order. A large file takes a second or
// more.
function taken_apart(text) {
	let tells = tells_of_secrets(text);

	if (tells === false)
		return { text };

	let tokens = jsonc.tokens(text);
	let found = with_secrets(text, read_tokens(text, tokens));
	let list = found.list, secrets = found.secrets;
	let urls = secret_urls(text, list);
	let ordered = in_order(text, list) && !length(filter(secrets, place => place.torn));

	if (tells == null && ordered && !length(secrets) && !length(urls) && !length(secret_files(text, list))) {
		let comments = map(filter(tokens, token => token.comment), token => unescaped(written(text, token)));

		if (!length(filter(comments, comment => mask_urls(comment) != comment)))
			return { text };
	}

	return { text, tokens, list, secrets, urls, ordered };
}

// The text of a configuration file as a user may see it who must not know its
// secrets: { content, masked, withheld }. "masked" counts what was replaced.
//
// The value of every secret member is replaced by MASK. A comment may hold
// anything, such as the password of before, and no rule tells which word of it
// that is: when a file has a secret, HIDDEN stands for every comment in it, one
// for one, so that each line keeps its number. When such a text is not in order,
// nobody can tell where its values are, and none of it is returned ("withheld").
// Only who may change the file can put it right, and gets to see it.
//
// "apart" is what taken_apart() gave for the text, if that was asked before.
export function mask_secrets(content, apart) {
	let text = `${content ?? ''}`;

	apart ??= taken_apart(text);

	if (!apart.tokens)
		return { content: text, masked: 0, withheld: false };

	if (!apart.ordered)
		return { content: '', masked: 0, withheld: true };

	let tokens = apart.tokens;
	let places = map(filter(apart.secrets, place => place.start != null), place => ({ ...place, text: '"' + MASK + '"' }));
	let whole = {};

	for (let place in places)
		whole[place.start] = true;

	// Of a secret that is a URL nothing stays.
	for (let url in apart.urls)
		if (url.text == null && !whole[url.start])
			push(places, { ...url, text: sprintf('%J', with_mask(url.value, url.places)) });

	for (let token in tokens) {
		if (!token.comment)
			continue;

		let comment = substr(text, token.start, token.end - token.start);

		if (substr(comment, 0, 2) == '/*')
			push(places, { ...token, text: '/* ' + HIDDEN + ' ' + replace(comment, /[^\n]+/g, '') + '*/' });
		else
			push(places, { ...token, text: (substr(comment, 0, 1) == '#' ? '# ' : '// ') + HIDDEN });
	}

	let out = [];
	let at = 0;
	let masked = 0;

	for (let place in sort(places, (a, b) => a.start - b.start)) {
		// In a list or an object that went as a whole
		if (place.start < at)
			continue;

		if (substr(text, place.start, place.end - place.start) != place.text)
			masked++;

		push(out, substr(text, at, place.start - at), place.text);
		at = place.end;
	}

	push(out, substr(text, at));

	return { content: join('', out), masked, withheld: false };
};

// Whether a text is one that mask_secrets() made: a secret member or the
// password of a URL is MASK, or a comment is HIDDEN and nothing else.
function holds_mask(content) {
	if (index(content, MASK) < 0 && index(content, HIDDEN) < 0)
		return false;

	let tokens = jsonc.tokens(content);
	let list = joined(read_tokens(content, tokens));

	for (let place in secret_values(content, list))
		if (list[place.first].string && place.start != null && decoded(written(content, list[place.first])) == MASK)
			return true;

	for (let url in secret_urls(content, tokens))
		for (let place in url.places)
			if (substr(url.value, place.at, place.size) == MASK)
				return true;

	for (let token in tokens)
		if (token.comment && match(one_line(written(content, token)), /^(#|\/\/|\/\*)[ \t]*\[hidden\][ \t\r]*(\*\/)?$/))
			return true;

	return false;
}

// What stands behind each word that names a secret, in a text of which nobody can
// tell more
function guessed_secrets(content) {
	let found = [];
	let lower = lc(content);

	for (let word in [ 'password', 'secret' ]) {
		let parts = split(lower, word);
		let at = 0;

		for (let i = 0; i + 1 < length(parts); i++) {
			at += length(parts[i]) + length(word);

			// The quote that ends the name must not count as one that begins
			// the value.
			let rest = substr(content, at, 4096);
			let value = match_start(substr(rest, length(match(rest, /^["']*[ \t\r\n]*[:=]?[ \t\r\n]*/)[0])),
				/^("([^"\r\n]*)|'([^'\r\n]*)|[^] \t\r\n,{}["']+)/);
			let quoted = value?.[2] ?? value?.[3];

			if (value)
				push(found, quoted ?? value[1], match(quoted ?? '', /^[^ \t\n,{}]*/)[0]);
		}
	}

	return filter(found, secret => !match(one_line(secret), /^[[:punct:][:space:]]*$/));
}

// What Kea may read from a string with its quotes: to Kea "\u0080" to "\u00ff" are one
// byte each, and two to the JSON reader of ucode.
function readings(literal) {
	return uniq([ decoded(literal), decoded(replace(literal, /\\(\\|u00([89A-Fa-f][0-9A-Fa-f]))/g,
		(all, what, code) => code ? chr(hex(code)) : all)) ]);
}

// A secret and what is left of it in a message: that ends at a NUL byte, and only its
// first line is kept, see error_lines().
function with_head(secret) {
	let start = split(secret, '\0')[0];
	let head = split(start, '\n')[0];

	return [ secret, start, head, trim(head) ];
}

// The numbers among these tokens that Kea may find too long, and quotes
function long_numbers(content, tokens) {
	let words = [], last = null;

	for (let token in tokens) {
		if (!token.string && !(token.char in [ 44, 58, 91, 93, 123, 125 ])) {
			let adjoins = last && last.token.start + 1 == token.start && last.token.text == token.text;

			last = { token, word: (adjoins ? last.word : '') + written(content, token) };

			if (adjoins)
				words[length(words) - 1] = last.word;
			else
				push(words, last.word);
		}
		else {
			last = null;
		}
	}

	return filter(words, word => length(word) >= 8);
}

// What kea-dhcp-ddns says in front of what it quotes of a key (from its source): of the
// name of an algorithm, of the number of bits of a digest, and of the key in base64
const OF_NAME = [ 'non terminating empty label in ', 'duplicate period in ', 'label is too long in ', 'invalid label type in ',
	'mixture of escaped digit and non-digit in ', 'escaped decimal is too large in ', 'incomplete textual name in ' ];
const OF_BITS = [ 'non-numeric digestbits: ' ];
const OF_KEY = [ 'base64 char set: ', 'base64: ', 'bits left over ' ];

// What it quotes of a key: "ALGORITHM:NAME:KEY" is split at its colons. It takes what
// stands between the first two for the algorithm, and what is behind them for the number
// of bits. The first part only with a line end in the key. A part of a few signs may be
// in any line of the log, so of such a one only what Kea says of it is masked.
function key_parts(key) {
	let parts = split(key, ':');
	let found = [ key ];

	for (let of_part in [ [ parts[1], OF_NAME ], [ join(':', slice(parts, 2)), OF_BITS ],
		[ index(key, '\n') >= 0 ? parts[0] : null, OF_KEY ] ]) {
		let part = of_part[0] ?? '';

		if (length(trim(part)) >= 4)
			push(found, part);
		else if (part != '')
			push(found, ...map(of_part[1], said => said + part));
	}

	return found;
}

// The first word of a file as C++ reads it, of any length a key may have
function first_word(file) {
	let text = fs.stat(file)?.type == 'file' ? fs.readfile(file, 65536) : null;

	return match_start(ltrim(text ?? '', ' \t\r\n\v\f'), /^[^ \t\r\n\v\f]+/)?.[0] ?? '';
}

// The secrets of a configuration text, as written between their quotes and as
// Kea reads them. An error of Kea's lexer quotes a string as it is written ("Bad
// escape in ..."), other messages as read. In a text that is not in order this is
// a guess: what stands behind each word that names a secret. "apart" is what
// taken_apart() gave.
function secret_texts(apart) {
	let content = apart.text;
	let found = [];

	for (let place in apart.secrets) {
		let tokens = slice(apart.list, place.first, place.last + 1);
		let strings = map(filter(tokens, token => token.string), token => written(content, token));
		// Of another password the daemons of OpenWrt quote no part, and one that is a number or
		// a word would be taken out of every line of the log.
		let named = apart.list[place.first - 2];
		let is_key = place.first < 2 || !named?.string || decoded(written(content, named)) == 'secret';

		for (let literal in strings) {
			push(found, substr(literal, 1, max(0, length(literal) - 2)));

			for (let value in readings(literal))
				for (let part in is_key ? key_parts(value) : [ value ])
					push(found, ...with_head(part));
		}

		if (!length(strings))
			push(found, place.start != null ? substr(content, place.start, place.end - place.start) :
				join('', map(tokens, token => written(content, token))));

		if (length(tokens) > 1)
			push(found, ...long_numbers(content, tokens));
	}

	for (let url in apart.urls)
		for (let value in readings(written(content, url)))
			for (let place in url_passwords(value)) {
				let password = substr(value, place.at, place.size);
				let port = split(password, '/')[0];

				push(found, ...with_head(password));

				// The hook of high availability takes what stands in front of a slash for a port.
				// It may be one letter, so only what Kea says of it (measured) is masked.
				if (port != '' && port != password)
					push(found, ...with_head('invalid port number ' + port));
			}

	// Kea quotes the first word of such a file when it is no key.
	for (let file in secret_files(content, apart.list))
		push(found, ...key_parts(first_word(file)));

	if (!apart.ordered)
		for (let secret in guessed_secrets(without_nul(content)))
			push(found, secret, join('\0', split(secret, NUL)));

	return filter(found, secret => !(secret in [ '', 'null', 'true', 'false' ]));
}

// The files Kea may read: those in the configuration directory that can be
// included, as { PATH: TEXT }. One that is a link counts as well, since the texts
// only serve to find what to mask.
function known_files(ctx) {
	let texts = {};

	for (let entry in (fs.lsdir(ctx.conf_dir) ?? [])) {
		let file = ctx.conf_dir + '/' + entry;

		if (match_line(entry, /\.(json|conf)$/) && fs.stat(file)?.type == 'file')
			texts[file] = fs.readfile(file) ?? '';
	}

	return texts;
}

// Whether a text has Kea read a file that is none of the known ones
function includes_another(content, files) {
	for (let part in slice(split(content, '<?'), 1)) {
		let file = match_start('<?' + substr(part, 0, 4096), DIRECTIVE)?.[1];

		if (file == null || !(file in files))
			return true;
	}

	return false;
}

// What Kea may quote of the files it reads: { secrets, unsure }. "unsure" when a
// secret may be in there that nobody can tell. "content" is a configuration that
// is in none of the files, and "apart" what taken_apart() gave for one of them.
function known_secrets(ctx, content, apart) {
	let files = known_files(ctx);
	let known = { secrets: [], unsure: false };

	for (let text in uniq([ content ?? '', ...values(files) ])) {
		if (includes_another(text, files))
			known.unsure = true;

		let parts = apart?.text == text ? apart : taken_apart(text);

		if (!parts.tokens)
			continue;

		if (!parts.ordered)
			known.unsure = true;

		push(known.secrets, ...secret_texts(parts));
	}

	// The longest first, so that a secret that holds another one goes whole.
	known.secrets = sort(uniq(filter(known.secrets, s => s != MASK)), (a, b) => length(b) - length(a));

	return known;
}

// A text from Kea with these secrets replaced by MASK. What was replaced is not
// looked at again: a secret may be "*".
function without_secrets(text, secrets) {
	let parts = [ text ];

	for (let secret in secrets) {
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

	return join(' ', split(mask_urls(join('', map(parts, part => part ?? MASK))), NUL));
}

// A text from Kea, its check or its log, with every secret of the files Kea may
// read replaced by MASK. "content" is a configuration the text is about and that
// is in none of the files. For users who may change the files: from a file that is
// not in order Kea may quote something that nobody can tell is a secret.
export function mask_known(ctx, text, content) {
	return type(text) == 'string' && text != '' ? without_secrets(text, known_secrets(ctx, content).secrets) : text;
};

// What a user who may only read gets of a check of Kea. When Kea refused a file
// and may quote a secret that nobody can tell, only the place of the error is left.
function told_to_reader(known, check) {
	let text = check.output;

	if (type(text) != 'string' || text == '')
		return text;

	if (check.valid || !known.unsure)
		return without_secrets(text, known.secrets);

	let place = match(text, /\.(conf|json):([0-9]+\.[0-9]+(-[0-9.]+)?):/)?.[2];

	return (place ? 'error at ' + place : 'the file has an error') + ' ' + HIDDEN;
}

// ---- checking and reading the files -----------------------------------------

export function validate_all(ctx) {
	let result = {};
	let known = known_secrets(ctx);

	for (let name in CONFIG_ORDER) {
		let file = path(ctx, name);
		let bin = binary(ctx, name);
		let installed = !!fs.access(bin, 'x');
		let exists = is_file(file);
		let check = installed && exists ? validate_file(ctx, name, file) : null;

		// A method for readers
		result[name] = {
			config: file,
			installed,
			exists,
			valid: check?.valid ?? false,
			output: check ? told_to_reader(known, check) : 'binary or config file is missing',
			warnings: check?.valid ? warnings(ctx, name, fs.readfile(file)) : []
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
		let apart = taken_apart(reply.content);
		let known = known_secrets(ctx, null, apart);
		let masked = mask_secrets(reply.content, apart);

		reply.content = masked.content;
		reply.masked = masked.masked;
		reply.withheld = masked.withheld;
		// A reader must not get a digest of the original secret values.
		delete reply.revision;
		reply.validation = told_to_reader(known, { valid: reply.valid, output: reply.validation });
	}

	return reply;
};

// For "own" of save(): the text is the one the other node of a pair has, or a backup.
export const SHARED = 'shared';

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
// - kea-dhcp-ddns quotes the first word of the "secret-file" of a key when that is no
//   key. Only a file directly in the configuration directory may be named, and not the
//   one with Kea's API password, or one that the file on the router names already. With "shared" the text is that of the other node
//   of a pair, where this was looked at when it was saved, and any file may be named.
// - A secret that a reader got masked must not be written back as MASK.
//
// Kea's lexer takes "<?" for the start of a directive and allows blanks and
// line ends around "include" and the file name: "<? include \"x\" ?>". Every
// "<?" of the text is checked as one, also within a string or a comment,
// so that no way of writing a directive is missed.
export function forbidden(ctx, name, content, shared) {
	let at = 0;

	for (let start = index(content, '<?'); start >= 0; start = index(substr(content, at), '<?')) {
		start += at;

		let directive = match_start(substr(content, start), DIRECTIVE);
		let file = directive?.[1];

		if (!file)
			return 'an include directive that the application cannot read';

		let base = match_line(file, /^\/(.*)\/([A-Za-z0-9_][A-Za-z0-9._-]*\.(json|conf))$/);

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
		if (type(hook) != 'object' || !match_line(trim(`${hook.library ?? ''}`, ' \t\r\n'), /(^|\/)libdhcp_run_script\.so$/))
			continue;

		let script = hook.parameters?.name;

		if (type(script) != 'string' || index(script, ctx.scripts_dir + '/') != 0 ||
		    match(one_line(script), /(^|\/)\.\.?(\/|$)/) || index(substr(script, length(ctx.scripts_dir) + 1), '/') >= 0)
			return sprintf('the script of the run_script hook: Kea runs scripts from %s only', ctx.scripts_dir);
	}

	// What the file names already is no news to who writes it.
	if (!shared && (index(unescape(content), 'secret-file') >= 0 || index(content, '<?') >= 0)) {
		let known = null;

		for (let key_file in secret_files(content, taken_apart(content).list ?? [])) {
			// To Kea a name ends at a NUL byte. One with that, or a line end, is refused.
			let base = match_line(key_file, /^\/(.*)\/([^\/]+)$/);
			let kind = fs.lstat(key_file)?.type;

			if (base && '/' + base[1] == ctx.conf_dir && base[2] != fs.basename(ctx.api_password) && (kind == null || kind == 'file'))
				continue;

			if (!known) {
				let now = fs.readfile(path(ctx, name)) ?? '';

				known = secret_files(now, taken_apart(now).list ?? []);
			}

			if (!(key_file in known))
				return sprintf('the secret-file %s: only a file directly in %s can be named there, and not the one with the API password', key_file, ctx.conf_dir);
		}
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
	return type(id) == 'string' && match_line(id, BACKUP_ID) != null;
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
	let ma = match_line(a, BACKUP_ID);
	let mb = match_line(b, BACKUP_ID);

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
		let m = match_line(existing, BACKUP_ID);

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

function save_unlocked(ctx, name, content, base, prepare, own) {
	if (!CONFIGS[name])
		return { result: false, error: 'invalid config name' };

	if (type(content) != 'string')
		return { result: false, error: 'invalid config content' };

	let refused = own && own != SHARED ? null : forbidden(ctx, name, content, own == SHARED);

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

	let before = ctx.changed ? { text: fs.readfile(file), revision: revision(file), changed: fs.stat(file)?.ctime,
		daemon: ctx.changing?.(name) } : null;

	if (!fs.rename(tmp, file)) {
		fs.unlink(tmp);
		return { result: false, error: 'failed to replace config' };
	}

	if (ctx.changed)
		ctx.changed(name, before);

	return {
		result: true,
		path: file,
		backup: id,
		revision: written,
		validation: check.output,
		warnings: warnings(ctx, name, content)
	};
}

// What a page has instead of the revision of a file that was not there
const NO_FILE = 'none';

// Validate new content, back up the current file and replace it. The file
// is never replaced by content the Kea binary rejects.
//
// "base" is the revision of the file the content was made from, as read()
// gave it. When the file is another one by now, nothing is saved: on a node
// of a pair an edit of the partner may have come in while a page was open,
// and the content would undo it. NO_FILE says that there was no file. Without a
// base that is not looked at.
//
// "own" is for a text that was in this file before and goes back into it:
// what forbidden() looks for came from here then, and is no way in. SHARED in its
// place is for one of the other node of a pair, and for a backup a user puts back: only
// its secret-file is let through.
export function save(ctx, name, content, base, prepare, own) {
	return locked(ctx, () => {
		if (CONFIGS[name] && type(base) == 'string' && base != '') {
			// '' without a file, and null for one that nobody could read just now
			let now = revision(path(ctx, name));

			if ((now === '' ? NO_FILE : now) != base)
				return { result: false, error: 'the file was changed meanwhile', changed: true };
		}

		if (base == NO_FILE)
			base = '';
		else if (base == '' && !prepare)
			base = null;

		return save_unlocked(ctx, name, content, base, prepare, own);
	});
};

function restore_unlocked(ctx, name, id, base, prepare, own) {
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
	let saved = save(ctx, name, content, base, prepare, own);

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

export function restore(ctx, name, id, base, prepare, own) {
	return locked(ctx, () => restore_unlocked(ctx, name, id, base, prepare, own));
};
