"use strict";
"require baseclass";
"require rpc";
"require ui";
"require kea.changes as changes";
"require kea.dialogs as dialogs";

/*
 * Calls to the luci.kea rpcd backend shared by the configuration pages,
 * and the save / apply sequence built on them.
 */

var callGetConfig = rpc.declare({
	object: "luci.kea",
	method: "getConfig",
	params: [ "name" ],
	expect: { "": {} },
	reject: true
});

/* The same for a user who may change the file: its secrets are not masked. */
var callGetConfigRaw = rpc.declare({
	object: "luci.kea",
	method: "getConfigRaw",
	params: [ "name" ],
	expect: { "": {} },
	reject: true
});

var callSaveConfig = rpc.declare({
	object: "luci.kea",
	method: "saveConfig",
	params: [ "name", "content", "base" ],
	expect: { "": {} },
	reject: true
});

/* What is saved and not in force, with the texts of the files */
var callWaitingRaw = rpc.declare({
	object: "luci.kea",
	method: "getWaitingRaw",
	expect: { waiting: [] },
	reject: true
});

var callRevertWaiting = rpc.declare({
	object: "luci.kea",
	method: "revertWaiting",
	params: [ "seen" ],
	expect: { "": {} },
	reject: true
});

var callNetworkInterfaces = rpc.declare({
	object: "luci.kea",
	method: "getNetworkInterfaces",
	expect: { interfaces: {} },
	reject: true
});

var callStatus = rpc.declare({
	object: "luci.kea",
	method: "getStatus",
	expect: { status: {} },
	reject: true
});

var callLeases = rpc.declare({
	object: "luci.kea",
	method: "getLeases",
	expect: { leases: {} },
	reject: true
});

var callReserveLease = rpc.declare({
	object: "luci.kea",
	method: "reserveLease",
	params: [ "family", "identifier", "address", "hostname" ],
	expect: { "": {} },
	reject: true
});

var callSetup = rpc.declare({
	object: "luci.kea",
	method: "setupFromDnsmasq",
	params: [ "dry_run", "replace", "cluster" ],
	expect: { "": {} },
	reject: true
});

var callMoveLeases = rpc.declare({
	object: "luci.kea",
	method: "moveDnsmasqLeases",
	expect: { "": {} },
	reject: true
});

var callLog = rpc.declare({
	object: "luci.kea",
	method: "getLog",
	params: [ "lines" ],
	expect: { "": {} },
	reject: true
});

var callServices = rpc.declare({
	object: "luci.kea",
	method: "getServices",
	expect: { services: {} },
	reject: true
});

var callDaemonState = rpc.declare({
	object: "luci.kea",
	method: "getDaemonState",
	expect: { daemons: {} },
	reject: true
});

var callGetPairDetails = rpc.declare({
	object: "luci.kea",
	method: "getPairDetails",
	expect: { pair: {} },
	reject: true
});

var callGetPair = rpc.declare({
	object: "luci.kea",
	method: "getPair",
	expect: { pair: {} },
	reject: true
});

var callSetPair = rpc.declare({
	object: "luci.kea",
	method: "setPair",
	params: [ "action", "seen" ],
	expect: { "": {} },
	reject: true
});

/*
 * A call to ha-cluster, not to the backend of this application. The
 * backend runs inside rpcd, and rpcd also serves the object of ha-cluster.
 * A call from rpcd to an object of its own waits for an answer that rpcd
 * cannot give while it waits: 30 seconds, during which nothing in LuCI is
 * answered. The browser can ask without that.
 */
var callHaNodes = rpc.declare({
	object: "ha-cluster",
	method: "nodes",
	expect: { "": {} },
	reject: true
});

var callInitAction = rpc.declare({
	object: "luci.kea",
	method: "setInitAction",
	params: [ "action", "anyway", "running" ],
	expect: { "": {} },
	reject: true
});

/* Why the partner cannot stand in while Kea reads its files. */
var RELOAD_REASONS = {
	"partner-away": _("The other server of the pair cannot stand in for this one at the moment: it is off, starting, in maintenance or has ended high availability, or the two have lost contact."),
	"maintenance": _("This server is in maintenance. Reading its files can end that."),
	"no-status": _("Kea does not say whether the other server of the pair can stand in for this one: its control socket does not answer.")
};

var callListBackups = rpc.declare({
	object: "luci.kea",
	method: "listBackups",
	params: [ "name" ],
	expect: { "": {} },
	reject: true
});

var callRestoreBackup = rpc.declare({
	object: "luci.kea",
	method: "restoreBackup",
	params: [ "name", "id" ],
	expect: { "": {} },
	reject: true
});

/* Daemon names as shown to the user, by backend config name. */
var DAEMONS = {
	dhcp4: "kea-dhcp4",
	dhcp6: "kea-dhcp6",
	dhcp_ddns: "kea-dhcp-ddns",
	ctrl_agent: "kea-ctrl-agent"
};

/* How long a daemon gets to come back after a reload before it is checked. */
var RELOAD_SETTLE_MS = 2500;

/*
 * The largest text of a file that a page can send, as JSON and in bytes. uhttpd
 * takes 64 KB in one call, and the rest of the call needs a part of that.
 */
var REQUEST_MAX = 64000;

/* A string goes in as text, not markup: see text() in widgets.js. */
function notify(message, kind) {
	ui.addNotification(null, E("p", {}, typeof message === "string" ? [ message ] : message), kind || "info");
}

/*
 * What an init action did besides Kea. With ha-cluster and Kea as its DHCP
 * server, the backend had ha-cluster bring its firewall rules up to date,
 * which the user did not ask for by name. Returns the sentence to add to
 * the report of the action, and warns when ha-cluster failed: Kea took its
 * configuration all the same.
 */
function clusterNote(result) {
	if (!result || result.cluster_firewall == null)
		return "";

	if (result.cluster_firewall)
		return " " + _("ha-cluster was told to bring its firewall rules up to date with the ports of the peer URLs.");

	notify(_("ha-cluster could not bring its firewall rules up to date. The ports of the peer URLs may be closed between the nodes: run /etc/init.d/ha-cluster firewall and look at the system log."), "warning");

	return "";
}

function wait(ms) {
	return new Promise(function(resolve) {
		window.setTimeout(resolve, ms);
	});
}

function isRunning(services, name) {
	var service = services && services[name];

	return !!(service && (service.running === true || service.running === 1));
}

function isEnabled(services, name) {
	var service = services && services[name];

	return !!(service && (service.enabled === true || service.enabled === 1));
}

/* Whether a daemon is switched off, which is not known of every one. */
function isOff(services, name) {
	var service = services && services[name];

	return !!(service && (service.enabled === false || service.enabled === 0));
}

function anyRunning(services) {
	return Object.keys(services || {}).some(function(name) {
		return isRunning(services, name);
	});
}

/*
 * A setting that Kea accepts when it checks a file and that keeps it from
 * serving, as the backend reports it, in words. Its "effect" tells the
 * kinds apart: with "no-start" the daemon exits when it starts, with
 * "no-listen" it may run without listening, with "no-pair" the servers of
 * a high availability pair cannot reach each other.
 */
function warningText(warning) {
	if (warning.code === "subnet-interface")
		return _("The subnet %s is bound to the interface %s, which is not among the interfaces Kea listens on. Kea takes it and answers nobody there: switch listening on for that interface on its tab.")
			.format(warning.value, warning.interface);

	if (warning.code === "socket-retries")
		return _("Kea is to listen on %s and does not try again when an interface is not ready. Started at boot before the interface is up, it opens no socket and stays that way. Set Socket Retries and Socket Retry Wait on the Global settings tab, for example 60 and 2000.")
			.format(warning.value);

	if (warning.code === "ha-url-port")
		return _("The URL %s of the peer %s has no port. Kea then listens on a port chosen at random and the partner cannot connect. Give every peer URL a port, as in http://192.168.1.2:8001/.")
			.format(warning.value, warning.peer);

	if (warning.code === "lease-path")
		return _("The lease file %s is not in %s. Kea takes its lease file from that directory only: name the file without a directory, or do not name it.")
			.format(warning.value, warning.directory);

	if (warning.code === "log-path")
		return _("The log file %s is not in %s. Kea writes log files to that directory only: use the output syslog instead.")
			.format(warning.value, warning.directory);

	/* The backend lists only so many of each effect, and this comes last. */
	if (warning.code === "more")
		return _("%d more of this kind are not listed.").format(warning.value);

	return String(warning.value || warning.code);
}

/* One paragraph per warning; a list would take the colors of the theme. */
function warningList(warnings) {
	return E("div", {}, warnings.map(function(warning) {
		return E("p", { "style": "margin: .25rem 0 .25rem 1rem" }, [ warningText(warning) ]);
	}));
}

function withEffect(warnings, effect) {
	return (warnings || []).filter(function(warning) {
		return warning.effect === effect;
	});
}

/*
 * Why a daemon may stop when it reads its file, to be asked before: paragraphs, or null
 * when nothing speaks for it. "file" is what the backend said of the file: with "error"
 * nobody knows. When its text is not valid, "validation" is what Kea says of it.
 */
function whyStops(label, file) {
	var start = withEffect(file.warnings, "no-start");

	if (file.valid === false)
		return E("div", {}, [
			E("p", {}, _("%s is running, and its configuration file does not pass the check of Kea. It is expected to stop when it reads it:").format(label)),
			E("pre", { "style": "white-space: pre-wrap; max-height: 18rem; overflow: auto" }, [ String(file.validation || "") ])
		]);

	if (start.length)
		return E("div", {}, [
			E("p", {}, _("The file is saved. %s is running, and it is expected to stop when it reads this configuration:").format(label)),
			warningList(start)
		]);

	return !file.error ? null :
		E("p", {}, _("%s is running, and its configuration file could not be checked (%s). If Kea does not accept it, the daemon stops when it reads it.")
			.format(label, file.error));
}

/* The states of high availability in which a server does not do its part. */
var HA_TROUBLE = { "terminated": true, "partner-down": true, "communication-recovery": true };

/*
 * What a running daemon says about itself, as the backend passes it on, in
 * words: { level, summary, details }. The level is "ok", "wait", "bad" or
 * "unknown". "bad" means that the process runs and does not serve where it
 * was told to: Kea reports its sockets as failed when it could not open
 * one of them, and names the interface in the message. That can be all it
 * was to listen on, or one interface of several.
 */
function describeDaemon(state) {
	var sockets, details = [], level, summary;

	if (!state || !state.reachable) {
		summary = !state ? _("state unknown") :
			state.reason === "no-control-socket" ? _("state unknown: its configuration names no control socket") :
			state.reason === "no-socket-module" ? _("state unknown: the package ucode-mod-socket is not installed") :
				_("state unknown: it does not answer on its control socket");

		return { level: "unknown", summary: summary, details: details };
	}

	sockets = state.sockets || {};

	if (sockets.status === "ready") {
		level = "ok";
		summary = _("listening");
	}
	else if (sockets.status === "retrying") {
		level = "wait";
		summary = _("still trying to open its sockets");
	}
	else if (sockets.status === "failed") {
		level = "bad";
		summary = _("could not open all of its sockets");
	}
	else {
		level = "unknown";
		summary = _("state of the sockets unknown");
	}

	(sockets.errors || []).forEach(function(error) {
		details.push(error);
	});

	/*
	 * High availability switches the DHCP service off while the servers
	 * start and synchronize, and on again when they are done. Without it,
	 * only a command does that, and it stays off.
	 */
	if (state.serving === false) {
		if ((state.ha || []).length) {
			level = level === "bad" ? level : "wait";
			details.push(_("It does not answer clients at the moment: high availability keeps the DHCP service switched off while the servers synchronize."));
		}
		else {
			level = "bad";
			details.push(_("It does not answer clients: its DHCP service was switched off by a command."));
		}
	}

	(state.ha || []).forEach(function(relation) {
		var local = relation.local || {};
		var remote = relation.remote || {};

		details.push(_("High availability (%s): this server, %s, is %s and in the state %s. Its partner %s is %s and was last seen in the state %s.")
			.format(relation.mode, local.name, local.role, local.state, remote.name, remote.role, remote.state) +
			(remote.interrupted ? " " + _("The connection to the partner is interrupted.") : ""));

		if (level === "ok" && (HA_TROUBLE[local.state] || remote.interrupted))
			level = "wait";
	});

	return { level: level, summary: summary, details: details };
}

/*
 * The daemons that are switched on and do not run, by their names. Kea does not
 * start one again that ended by itself.
 */
function idle(services) {
	return Object.keys(services || {}).filter(function(name) {
		return isEnabled(services, name) && !isRunning(services, name);
	});
}

/*
 * What the service of a pair says is not applied on this node: daemons by their
 * names, and "services" for all of the switches.
 */
function notApplied(state) {
	return ((state && state.problems) || []).filter(function(problem) {
		return problem.node === state.me && problem.code === "not-applied";
	}).map(function(problem) {
		return problem.item;
	});
}

/*
 * The codes of uhttpd and of ubus for a call that was not begun: the router has no such
 * object or method now, or takes the request for none. With 6 it refuses the call, in
 * luci-rs also when the page may not do it and the user may.
 */
var NOT_BEGUN = [ "-32600", "-32601", "-32602", "-32700", "1", "2", "3", "4", "6", "8" ];

/* Why a call failed. LuCI adds where in its own code that was noticed, line by line. */
function reasonOf(err) {
	return String((err && err.message) || err).split("\n")[0];
}

function codeOf(err) {
	return (/ failed with (?:error|ubus code) (-?[0-9]+):/.exec(reasonOf(err)) || [])[1];
}

/* In luci-rs -32000 is any other failure too, such as a call that takes longer than it waits. */
function isNotBegun(err) {
	return NOT_BEGUN.indexOf(codeOf(err)) >= 0 || / failed with error -32000: Object not found/.test(reasonOf(err));
}

/*
 * What stands in for the reply of a call that was surely not carried out, or null when
 * nobody knows. "why" is for a sentence about what was to follow something else.
 */
function notBegun(err) {
	var why = isNotBegun(err) ? _("the router did not take the request (%s)").format(reasonOf(err)) :
		changes.isDenied(err) ? _("this user has no permission for it") :
			err && err.name === "SessionError" ? _("the login has expired") : null;

	return why ? { result: false, unanswered: true, refused: true, why: why, error: _("Nothing was changed: %s.").format(why) } : null;
}

/*
 * What stands in for the reply of a call that changes something and got none.
 * LuCI waits for 20 seconds, and the router goes on after that. The note at the
 * top of the page comes when it is done with it: it does one call after another.
 *
 * Two codes of ubus come from the router when it was done with the call: 5 has no answer
 * with it, as when that would be too large to be sent, and 9 is for an error on the way.
 */
function unanswered(err) {
	var says = {
		5: _("The router has carried this out, but its answer did not come through. Load the page again to see what it has."),
		9: _("The router met an error while it carried this out (%s), and a part of it may be done. Load the page again to see what it has, and look in the system log.")
	}[codeOf(err)] || _("The router gave no answer in time (%s). It may still carry this out: load the page again in a moment to see what it has.");

	changes.refresh();

	return notBegun(err) || { result: false, unanswered: true, error: says.format(reasonOf(err)) };
}

/*
 * The same when what had to be known first was not told, so that nothing was
 * asked for: neither a guess nor a word of what Kea does would be true. "untold"
 * tells it from a call that may still be carried out.
 */
function untold(err) {
	changes.refresh();

	return notBegun(err) || {
		result: false,
		unanswered: true,
		untold: true,
		error: _("The router gave no answer in time (%s), so nothing was applied. Try it again in a moment.")
			.format(reasonOf(err))
	};
}

/* What to say of a file that was saved when the call that was to apply it failed, and of switches */
function onlySaved(reply) {
	return reply.refused ? _("configuration saved, but not applied: %s.").format(reply.why) :
		_("configuration saved") + ". " + reply.error;
}

function onlySwitched(reply) {
	return reply.refused ? _("Kea service settings saved, but not applied: %s.").format(reply.why) :
		_("Kea service settings saved") + ". " + reply.error;
}

/* Whether a page can send this: the router would close the connection, and nobody could tell why. */
function fits(value) {
	return new Blob([ JSON.stringify(value) ]).size <= REQUEST_MAX;
}

/*
 * The saves of this page that got no answer, by the name of the file: { base, text, made }.
 * Each may be carried out all the same, now or later, as long as the file is at the revision
 * it was made from: "base". "made" is the revision that came of it, once the page saw it.
 */
var unsure = {};

/*
 * Those that may have changed the file since "from", each by itself or after another of
 * them. One that starts anywhere else is none: somebody else wrote before it.
 */
function unsureOf(name, from) {
	var reached = [ from ];
	var found = [];
	var more;

	do {
		more = (unsure[name] || []).filter(function(save) {
			return found.indexOf(save) < 0 && reached.indexOf(save.base) >= 0;
		});
		found = found.concat(more);
		reached = reached.concat(more.map(function(save) {
			return save.made;
		}));
	} while (more.length);

	return found;
}

/*
 * No clicks and no typing in the page until the function it returns is called.
 * Dialogs, messages and the menu are outside of it. A browser that does not know
 * "inert" goes on as before.
 */
function holdPage() {
	var page = document.getElementById("view");
	var focused = document.activeElement;

	if (!page)
		return function() {};

	page.inert = true;
	page.style.opacity = "0.6";
	page.setAttribute("aria-busy", "true");

	return function() {
		page.inert = false;
		page.style.opacity = "";
		page.removeAttribute("aria-busy");

		/* It lost the focus, which a user of the keyboard needs back. */
		if (focused && page.contains(focused) && document.activeElement === document.body)
			focused.focus({ preventScroll: true });
	};
}

return baseclass.extend({
	unanswered: unanswered,
	onlySwitched: onlySwitched,
	fits: fits,

	/*
	 * A configuration file as the user may see it. Who may change it gets
	 * it as it is; who may only read it gets its passwords and secrets
	 * masked, and "masked" counts them. A text with a masked secret cannot
	 * be saved.
	 */
	getConfig: function(name) {
		return callGetConfigRaw(name).catch(function(err) {
			if (!changes.isDenied(err))
				throw err;

			return callGetConfig(name);
		}).catch(function(err) {
			/* An empty file would be a guess, and the next save would make it true. */
			return {
				result: false,
				unanswered: true,
				error: _("The router gave no answer in time (%s), so the file is not shown. Load the page again in a moment.")
					.format(reasonOf(err))
			};
		});
	},

	/* What is installed and set up, or null without an answer */
	getStatus: function() {
		return L.resolveDefault(callStatus(), null);
	},

	/* The leases of the daemons, or null without an answer */
	getLeases: function() {
		return L.resolveDefault(callLeases(), null);
	},

	/* What a page shows in the place of what the router did not send */
	noAnswer: function() {
		return E("p", { "class": "alert-message warning kea-unanswered" },
			_("The router gave no answer in time. Load the page again in a moment."));
	},

	/*
	 * Reserve the address of a lease for its client, then make a running
	 * daemon read the file. When it does not run, nothing else that waits is
	 * applied: nobody pressed Save & Apply. Resolves to true when the reservation
	 * was written.
	 */
	reserveLease: function(family, identifier, address, hostname) {
		var self = this;

		return callReserveLease(family, identifier, address, hostname).catch(unanswered).then(function(reply) {
			var warnings;

			if (reply && reply.unanswered) {
				notify(self.daemonName(family) + ": " + reply.error, "danger");
				return false;
			}

			if (!reply || !reply.result) {
				notify(self.daemonName(family) + ": " + _("the address was not reserved: %s")
					.format((reply && reply.error) || _("no answer")), "danger");
				return false;
			}

			warnings = withEffect(reply.warnings, "no-start");
			changes.refresh();

			if (warnings.length)
				self.notifyWarnings(family, warnings);

			return self.applyConfig(family, warnings, true).then(function() {
				return true;
			});
		}).catch(function(err) {
			notify(self.daemonName(family) + ": " + _("the address was not reserved: %s").format(err.message || err), "danger");
			return false;
		});
	},

	/*
	 * The last Kea messages of the system log, oldest first, as "lines",
	 * and where each daemon is configured to write its log, as "outputs".
	 * "unavailable" says that this user may not read it, and "unanswered" that
	 * no answer came.
	 */
	getLog: function(lines) {
		return callLog(lines).then(function(result) {
			return { lines: result.lines || [], outputs: result.outputs || {} };
		}).catch(function(err) {
			return changes.isDenied(err) ? { unavailable: true } : { unanswered: true };
		});
	},

	/* What each running DHCP daemon says about itself: { dhcp4, dhcp6 }, or null without an answer. */
	getDaemonState: function() {
		return L.resolveDefault(callDaemonState(), null);
	},

	/*
	 * What ha-cluster answers about the nodes of its cluster, as it is;
	 * an empty object when ha-cluster is not there to ask.
	 */
	getHaNodes: function() {
		return L.resolveDefault(callHaNodes(), {});
	},

	/* The nodes of a high availability pair; kea.pair puts it in words. */
	getPair: function() {
		return L.resolveDefault(this.askPair(), {});
	},

	/* The same, but it fails when the router gives no answer. */
	askPair: function() {
		return callGetPairDetails().catch(function(err) {
			if (!changes.isDenied(err))
				throw err;

			return callGetPair();
		});
	},

	notApplied: notApplied,

	/* "start", "stop", "retry" or "seen", see setPair in the backend. */
	setPair: function(action, lost) {
		var seen = Object.create(null);

		(lost || []).forEach(function(entry) {
			seen[entry.node] = Math.max(seen[entry.node] || 0, entry.at);
		});

		return callSetPair(action, action === "seen" ? JSON.stringify(seen) : "").catch(unanswered);
	},

	describeDaemon: describeDaemon,

	/*
	 * The configuration made from dnsmasq's settings: with "dryRun" what it
	 * would be, otherwise written where the file is still the sample, or
	 * with "replace" over a file of the user's own. "cluster" is the reply
	 * of ha-cluster about its nodes, or {}.
	 */
	setupFromDnsmasq: function(dryRun, cluster, replace) {
		return callSetup(dryRun !== false, replace === true, cluster || {}).catch(function(err) {
			if (dryRun === false)
				return unanswered(err);

			return changes.isDenied(err) ? { result: false, reason: _("this user has no permission for it") } : null;
		});
	},

	/* The Kea components of /etc/config/kea: { dhcp4: { enabled, running }, ... }. */
	/* What procd and UCI say of the daemons, or null without an answer. */
	getServices: function() {
		return L.resolveDefault(callServices(), null);
	},

	idle: idle,

	/* The same names as the pages show them */
	idleServices: function(services) {
		return idle(services).map(this.daemonName, this).join(", ");
	},

	/*
	 * What runs once Kea has had some time with its files: a daemon that does not
	 * start with its file ends a moment later. Resolves to what getServices() says, or
	 * to null without an answer, which is told then. "label" is what that is about.
	 */
	settled: function(label) {
		return wait(RELOAD_SETTLE_MS).then(function() {
			return callServices();
		}).catch(function(err) {
			notify(label + ": " +
				_("Kea was told to read its files. Whether it runs since is not known, the router gave no answer in time (%s): look at the Services page.")
					.format(reasonOf(err)), "warning");

			return null;
		});
	},

	/* Name the daemons that do not run after "action", although they are to. */
	tellIdle: function(names, action) {
		notify(names.map(this.daemonName, this).join(", ") + ": " + (action === "reload" ?
			_("the service is not running after the reload. Check the system log.") :
			_("the service is not running after the start. Check the system log.")), "danger");
	},

	/* Hand the leases of dnsmasq to a running kea-dhcp4. */
	moveDnsmasqLeases: function() {
		return callMoveLeases().catch(unanswered);
	},

	/*
	 * A note for Overview and Services while the DHCPv4 server is not set
	 * up yet, with the way to the Setup page; null when it is.
	 */
	setupNote: function(status) {
		var reasons = ((status || {}).setup || {}).unconfigured || [];
		var texts = {
			"missing": _("there is no configuration file"),
			"sample": _("the configuration file is still the example the Kea package installed"),
			"no-interfaces": _("it listens on no interface"),
			"no-subnets": _("it has no subnet")
		};

		if (!reasons.length)
			return null;

		return E("div", { "class": "alert-message notice kea-not-set-up" }, [
			E("p", {}, [ _("The DHCPv4 server of Kea is not set up yet: %s.").format(reasons.map(function(reason) {
				return texts[reason] || reason;
			}).join(", ")) ]),
			E("p", {}, [
				E("a", { "href": L.url("admin/services/kea/setup") }, _("Set it up from the settings of dnsmasq")),
				" ",
				_("or on the DHCPv4 page.")
			])
		]);
	},

	clusterNote: clusterNote,

	/* The interfaces of OpenWrt, or null without an answer */
	getInterfaces: function() {
		return L.resolveDefault(callNetworkInterfaces(), null).then(function(result) {
			return result && (result.items || []);
		});
	},

	/* The backups of a file, or null without an answer */
	listBackups: function(name) {
		return L.resolveDefault(callListBackups(name), null).then(function(result) {
			return result && (result.items || []);
		});
	},

	daemonName: function(name) {
		return DAEMONS[name] || name;
	},

	notify: notify,

	/* Say which daemons a start or a reload left alone with their change. */
	tellLeft: function(names) {
		notify(_("%s goes on with the configuration it had: Kea is started again only for another file than the one it was started with. Restart Kea on the Services page.")
			.format(names.map(this.daemonName).join(", ")), "danger");
	},

	/*
	 * Boxes that say what Kea will do with a file beyond accepting it, or
	 * null when there is nothing to say. "warnings" is what the backend
	 * returns with a file that passed the check of the Kea binary.
	 */
	renderWarnings: function(warnings) {
		var start = withEffect(warnings, "no-start");
		var listen = withEffect(warnings, "no-listen");
		var pair = withEffect(warnings, "no-pair");
		var boxes = [];

		if (start.length)
			boxes.push(E("div", { "class": "alert-message warning kea-start-warnings" }, [
				E("p", {}, _("Kea accepts this configuration when it checks it, but does not start with it:")),
				warningList(start)
			]));

		if (listen.length)
			boxes.push(E("div", { "class": "alert-message warning kea-listen-warnings" }, [
				E("p", {}, _("With this configuration Kea may run without listening after a boot:")),
				warningList(listen)
			]));

		if (pair.length)
			boxes.push(E("div", { "class": "alert-message warning kea-pair-warnings" }, [
				E("p", {}, _("With this configuration the servers of the high availability pair cannot reach each other, and each serves as if it were alone:")),
				warningList(pair)
			]));

		return boxes.length ? E("div", {}, boxes) : null;
	},

	/* Show why a save or restore was refused, with the Kea output if any. */
	notifyFailure: function(result, fallback) {
		var output = result && (result.validation || result.detail);

		ui.addNotification(null, E("div", {}, [
			E("p", {}, [ result && result.error ? result.error : fallback ]),
			output ? E("pre", {
				"style": "white-space: pre-wrap; max-height: 18rem; overflow: auto"
			}, [ output ]) : ""
		]), "danger");
	},

	/*
	 * Write a configuration file. The backend validates the content with
	 * the Kea binary and keeps a backup before replacing the file.
	 * Resolves to the reply of the backend when the file was written, and
	 * to false when it was refused.
	 *
	 * "revision" is the one that came with the file the content was made
	 * from: the backend refuses to undo what was written since. Without one
	 * there was no file, and there must be none now.
	 */
	saveConfig: function(name, content, revision) {
		var self = this;
		var from = revision || "none";
		var send = function(base) {
			return callSaveConfig(name, content, base).then(function(result) {
				/* The page goes by the revision of this one now. */
				if (result && result.result)
					delete unsure[name];

				return result;
			}, function(err) {
				var reply = unanswered(err);

				if (!reply.refused)
					unsure[name] = (unsure[name] || []).concat({ base: base, text: content });

				return reply;
			}).then(function(result) {
				if (!result || !result.changed || !unsureOf(name, from).length)
					return result;

				/* What changed the file may be a save that got no answer: this goes on from that. */
				return callGetConfigRaw(name).then(function(file) {
					if (!file || !(file.result || file.missing))
						throw new Error((file && file.error) || "-");

					var own = unsureOf(name, from).filter(function(save) {
						return save.made ? save.made === file.revision : save.text === file.content;
					})[0];

					if (!own || file.revision === base)
						return result;

					/* The file is at each revision once, so no other save from there was carried out. */
					own.made = file.revision;
					unsure[name] = unsure[name].filter(function(save) {
						return save === own || save.base !== own.base;
					});

					return file.revision;
				}).then(function(next) {
					return next === result ? result : send(next);
				}, function(err) {
					return {
						result: false,
						error: _("Nothing was saved: the file has changed, maybe by the save before, and the router did not tell what is in it (%s). Save again in a moment.")
							.format(reasonOf(err))
					};
				});
			});
		};

		if (!fits(content)) {
			notify(self.daemonName(name) + ": " +
				_("nothing was saved. The file is too large to be sent from this page: the web server of the router takes 64 KB at once. Change it on the router itself, in /etc/kea."), "danger");
			return Promise.resolve(false);
		}

		return send(from).then(function(result) {
			if (result && result.changed) {
				notify(self.daemonName(name) + ": " +
					_("nothing was saved. The file was changed while this page was open: by the other node of the pair, on another page, by another program, or by this page itself when it got no answer. Reset the page to see the present configuration, then make your change again."), "danger");
				return false;
			}

			if (!result || !result.result) {
				self.notifyFailure(result, _("Failed to save the Kea configuration."));
				return false;
			}

			return result;
		});
	},

	/*
	 * Whether a save from this revision got no answer. Then nobody knows what is in the
	 * file, also when the page shows what was loaded.
	 */
	isUnsure: function(name, revision) {
		return unsureOf(name, revision || "none").length > 0;
	},

	/* Tell the user that a file was written that Kea will not start with. */
	notifyWarnings: function(name, warnings) {
		ui.addNotification(null, E("div", { "class": "kea-start-warnings" }, [
			E("p", {}, [ this.daemonName(name) + ": " +
				_("the file is written. Kea accepts it when it checks it, but does not start with it:") ]),
			warningList(warnings)
		]), "warning");
	},

	restoreBackup: function(name, id) {
		var self = this;

		return callRestoreBackup(name, id).catch(unanswered).then(function(result) {
			if (!result || !result.result) {
				self.notifyFailure(result, _("Failed to restore the backup."));
				return false;
			}

			changes.refresh();

			if (withEffect(result.warnings, "no-start").length)
				self.notifyWarnings(name, withEffect(result.warnings, "no-start"));

			return true;
		});
	},

	/*
	 * Save a configuration file and, with "apply", make the running daemon
	 * read it. Resolves as saveConfig() does, whether or not the file was
	 * applied.
	 */
	write: function(name, content, apply, revision) {
		var self = this;

		return this.saveConfig(name, content, revision).then(function(saved) {
			var warnings;

			/* Kea refused the content: nothing was written. */
			if (!saved)
				return false;

			/* What only matters at the next boot is shown on the page, not here. */
			warnings = withEffect(saved.warnings, "no-start");

			if (warnings.length)
				self.notifyWarnings(name, warnings);

			return (apply ? self.applyConfig(name, warnings) :
				warnings.length ? changes.refresh() : self.tellSaved(name)).then(function() {
				return saved;
			});
		});
	},

	/*
	 * What a file that was saved and not applied needs to come into force. A
	 * daemon that does not run reads it when it is started, and nothing waits.
	 */
	tellSaved: function(name, restored) {
		var self = this;
		var done = restored ? _("backup restored") : _("configuration saved");

		return Promise.all([
			changes.refresh(),
			L.resolveDefault(callServices(), null)
		]).then(function(data) {
			/* Without an answer it is told as one that waits. */
			var waits = data[0] ? data[0].some(function(item) {
				return item.name === name;
			}) : !data[1] || isRunning(data[1], name);
			var says = "";

			if (data[1])
				says = " " + (isRunning(data[1], name) ?
					_("Kea runs with it already.") :
					_("The service is not running; start it from the Services page."));

			notify(self.daemonName(name) + ": " + (waits ?
				done + ", " + _("not applied yet. Apply it with Save & Apply, or with Unsaved Changes at the top of the page.") :
				done + "." + says));

			return true;
		});
	},

	/*
	 * Have Kea read its files: "action" is "reload", "restart", which starts every
	 * daemon again, or "start", which is a reload for those that run. This is for all
	 * daemons at once, so the user is asked first when one of them that runs is
	 * expected to stop with what is in its file by now, whoever changed that:
	 * see checkFiles(). "warnings" has what the backend said of files just saved, by
	 * name, and these are not checked once more. And the user is asked on a node whose
	 * partner cannot answer the clients meanwhile. Resolves to the reply of the backend, or to { later: true }
	 * when the user says no. "started" in it has the daemons that were switched
	 * on since the last time, which are to run from now on. A reload that leaves a
	 * daemon with a change alone is followed by a restart, and "left" has those that
	 * still wait because the user said no to that, or because it was not done.
	 *
	 * A reload is for a Kea that runs, and so is a restart with "running", which says
	 * that it ran a moment ago: procd would start one that somebody stopped meanwhile.
	 * It resolves to { stopped: true } then, and nothing was done. The same goes for each
	 * of them when Kea ran at first, but for a Start or a Restart that the user said yes
	 * to after that. The backend looks whether it runs, right before it acts.
	 */
	reloadKea: function(action, warnings, running) {
		var self = this;
		var title = { start: _("Start Kea"), reload: _("Reload Kea"), restart: _("Restart Kea") }[action];
		var anyway = { start: _("Start anyway"), reload: _("Reload anyway"), restart: _("Restart anyway") }[action];
		var started = [];
		/* Whether it is for a Kea that runs. */
		var only = false;
		/* Resolves to null when it is to go on, and to the answer otherwise. */
		var ask = function(title, message, anyway) {
			return dialogs.ask(title, message, anyway).then(function(yes) {
				only = action === "reload" || !!running;

				return yes ? null : { later: true };
			});
		};
		/* On a pair it is up to the user when the partner cannot stand in. */
		var act = function(action, title, anyway) {
			return callInitAction(action, false, only).catch(unanswered).then(function(result) {
				if (!result || !result.reason)
					return result;

				return ask(title, [
					E("p", {}, [ RELOAD_REASONS[result.reason] || RELOAD_REASONS["partner-away"] ]),
					E("p", {}, _("Clients may get no answer until Kea has read its files and is ready again, usually for less than half a minute. Addresses in use stay valid."))
				], anyway).then(function(end) {
					return end || callInitAction(action, true, only).catch(unanswered);
				});
			});
		};

		/* What runs comes first: these are answered one after the other. */
		return Promise.all([
			callServices().catch(untold),
			this.getWaiting()
		]).then(function(data) {
			var services = data[0];
			var found = data[1];
			var files = {};

			/* Nobody could be asked about a daemon that would stop. */
			if (found.error || services.error)
				return found.error ? found : services;

			only = anyRunning(services);

			if (running && !only)
				return { result: false, stopped: true };

			Object.keys(warnings || {}).forEach(function(name) {
				files[name] = { warnings: warnings[name] };
			});

			found.items.forEach(function(item) {
				if (item.kind === "file")
					files[item.name] = { warnings: item.warnings };
				else if (item.kind === "on")
					started.push(item.name);
			});

			return self.checkFiles(services, Object.keys(warnings || {})).then(function(checked) {
				if (!checked)
					return { result: false, stopped: true };

				/* One that is switched off is to stop. */
				Object.keys(files).forEach(function(name) {
					if (isOff(services, name))
						delete files[name];
				});

				Object.keys(checked).forEach(function(name) {
					var noted = (files[name] || {}).warnings;

					/* What the note has counts when the check gave no answer. */
					files[name] = Object.assign({}, checked[name],
						(checked[name].warnings || []).length ? null : { warnings: noted });
				});

				return files;
			}, untold);
		}).then(function(files) {
			var reasons;

			/* No answer, see above, or Kea was stopped meanwhile. */
			if (files.error || files.stopped)
				return files;

			reasons = Object.keys(files).map(function(name) {
				return whyStops(self.daemonName(name), files[name]);
			}).filter(Boolean);

			return !reasons.length ? null : ask(title, reasons.concat(E("p", {}, _("Without a reload it keeps running with its previous configuration until it is restarted."))), anyway);
		}).then(function(end) {
			return end || act(action, title, anyway).then(function(result) {
				/* A press on Start is no wish to end a Kea that runs. */
				if (action !== "reload" || !result || !result.result || !(result.left || []).length)
					return result;

				/* For these a reload was nothing: their file is the one they were started with. */
				only = true;

				return act("restart", _("Restart Kea"), _("Restart anyway")).then(function(again) {
					var refused = again && again.refused;

					if (again && !refused && (again.result || again.unanswered || again.stopped))
						return again;

					/* What this says of the restart is not true of the reload before it. */
					if (refused)
						notify(_("Kea was not restarted: %s.").format(again.why), "danger");

					if (refused || (again && again.later))
						self.tellLeft(result.left);
					else
						notify(_("%s had to be started again for its configuration, and that failed. Check the system log.")
							.format(result.left.map(self.daemonName).join(", ")), "danger");

					/* The others were reloaded. */
					return result;
				});
			});
		}).then(function(answer) {
			return changes.refresh().then(function() {
				return answer ? Object.assign({ started: started }, answer) : answer;
			});
		});
	},

	/*
	 * What Kea says of the file of every daemon that runs and is to go on, by name, but
	 * for those of "known": see whyStops(). One after the other, as each takes a run of
	 * Kea, and the browser waits only so long for what it asks for at once. Resolves to
	 * null when Kea was stopped in that time: nobody wants it started again then. For a
	 * user who may not have the files checked it fails, as what follows would.
	 */
	checkFiles: function(services, known) {
		var files = {};
		var names = Object.keys(services).filter(function(name) {
			return known.indexOf(name) < 0 && isRunning(services, name) && !isOff(services, name);
		});

		return names.reduce(function(before, name) {
			return before.then(function() {
				return callGetConfigRaw(name).then(function(file) {
					files[name] = file || { error: _("no answer") };
				}, function(err) {
					if (changes.isDenied(err))
						throw err;

					files[name] = { error: reasonOf(err) };
				});
			});
		}, Promise.resolve()).then(function() {
			return !names.length ? files : callServices().then(function(after) {
				return anyRunning(after) ? files : null;
			});
		});
	},

	/*
	 * What is saved and not in force: { items: [ { name, kind } ], full }, see
	 * changes.uc. Who may change the files gets their texts with it, and "full"
	 * says so. Without an answer there is an "error" to show, as in untold().
	 */
	getWaiting: function() {
		return callWaitingRaw().then(function(items) {
			return { items: items, full: true };
		}).catch(function(err) {
			if (!changes.isDenied(err))
				return Object.assign({ items: [], full: false }, untold(err));

			return changes.refresh().then(function(items) {
				return Object.assign({ items: items || [], full: false }, items ? null : {
					unanswered: true,
					untold: true,
					error: _("The router did not say what waits. Load the page again in a moment.")
				});
			});
		});
	},

	/*
	 * Save & Apply without anything new to save: what was saved before is what
	 * the user wants applied. On a node of a pair the service may know of a change
	 * nobody made on a page. "seen" is the list the user was shown, if it was one: when
	 * something else waits by now nothing is applied, and it resolves to null.
	 */
	applyWaiting: function(seen) {
		var self = this;
		var key = function(items) {
			return JSON.stringify(items.map(function(item) {
				return [ item.name, item.kind, item.revision || "" ];
			}));
		};

		return Promise.all([
			this.getWaiting(),
			this.askPair(),
			callServices()
		]).catch(function(err) {
			return [ untold(err) ];
		}).then(function(data) {
			var named = function(kinds) {
				return data[0].items.filter(function(item) {
					return kinds.indexOf(item.kind) >= 0;
				}).map(function(item) {
					return item.name;
				});
			};
			var other;
			var names;
			var switched;

			if (data[0].error) {
				notify(data[0].error, "danger");
				return false;
			}

			names = named([ "file", "on" ]);
			switched = named([ "on", "off" ]).length > 0;

			notApplied(data[1]).forEach(function(item) {
				/* The switches are one item of a pair, and no daemon. */
				if (item === "services")
					switched = true;
				else if (names.indexOf(item) < 0)
					names.push(item);
			});

			other = !!seen && key(seen) !== key(data[0].items);

			/* A reload would start a Kea that was stopped, maybe since the user was asked. */
			if (!anyRunning(data[2]) || (!names.length && !switched) || (other && !data[0].items.length)) {
				changes.refresh();

				return self.tellNothingWaits(data[2]);
			}

			if (other) {
				notify(_("Nothing was applied: what waits has changed meanwhile. Look at the changes again."), "danger");

				return changes.refresh().then(function() {
					return null;
				});
			}

			return self.applyConfigs(names, null, switched ? named([ "on" ]) : null, true);
		});
	},

	/* Nothing to apply, but Kea may be stopped all the same. */
	tellNothingWaits: function(services) {
		var names = this.idleServices(services);

		notify(names ?
			_("There are no changes to apply to a running service. %s is switched on and does not run; start it from the Services page.").format(names) :
			_("There are no changes to save or to apply."));

		return false;
	},

	/* Every file goes back to what Kea runs with, and every switch, too. */
	revertWaiting: function(items) {
		var self = this;
		var seen = items.map(function(item) {
			return { name: item.name, kind: item.kind, revision: item.revision };
		});

		return callRevertWaiting(seen).catch(unanswered).then(function(result) {
			var taken = (result && result.taken) || [];

			if (result && result.result) {
				/* What the page shows is what was taken back. */
				window.location.reload();
				return true;
			}

			if (result && result.changed)
				notify(taken.length ?
					_("Not everything was taken back: what waits has changed meanwhile. Look at the changes again.") :
					_("Nothing was taken back: what waits has changed meanwhile. Look at the changes again."), "danger");
			else
				self.notifyFailure(result, _("Failed to take the changes back."));

			if (taken.length)
				notify(_("Taken back before that: %s. Load the page again to see it.").format(taken.map(function(name) {
					return self.daemonName(name);
				}).join(", ")), "danger");

			return changes.refresh().then(function() {
				return false;
			});
		});
	},

	/*
	 * Make a running daemon pick up its saved configuration and report
	 * whether it is still running afterwards. A stopped daemon is left
	 * stopped: starting DHCP service is a decision for the Services page.
	 *
	 * With "warnings" the daemon is expected not to come back, so the user
	 * is asked before it is reloaded. For "alone" see applyConfigs().
	 */
	applyConfig: function(name, warnings, alone) {
		var by = {};

		by[name] = warnings || [];

		return this.applyConfigs([ name ], by, null, alone);
	},

	/*
	 * The same for more than one daemon: one reload is for all of them.
	 * "warnings" has those of each by its name. "switched" is a list when a daemon was
	 * switched on or off as well: those of "names" that were switched on, and are to run
	 * afterwards. With "alone" nothing is applied when none of "names" runs. Without it a
	 * file was saved with Save & Apply just now, and what else waits is applied then.
	 */
	applyConfigs: function(names, warnings, switched, alone) {
		var self = this;
		var label = function(list) {
			return list.map(function(name) {
				return self.daemonName(name);
			}).join(", ") || "Kea";
		};
		/* Of one that was switched on no configuration was saved, and it does not run. */
		var filesOf = function(names) {
			return names.filter(function(name) {
				return (switched || []).indexOf(name) < 0;
			});
		};
		/* "says" is for the files, and "or" when there are only switches. */
		var tellSaved = function(says, or) {
			var files = filesOf(names);

			notify(switched && !files.length ? or : label(files) + ": " + says, "danger");
			return false;
		};
		var later = function() {
			var files = filesOf(names);

			if (files.length)
				notify(label(files) + ": " + _("configuration saved, not applied. The daemon runs with its previous configuration."));

			if (switched)
				notify(_("Kea service settings saved, not applied yet. Apply them with Save & Apply, or with Unsaved Changes at the top of the page."));

			return false;
		};
		var tellStopped = function(list) {
			notify(label(list) + ": " + _("configuration saved. The service is not running; start it from the Services page."));
			return false;
		};
		/*
		 * The same after a reload for something else: that starts one again which had
		 * ended by itself, since its file has changed.
		 */
		var tellSince = function(list, done) {
			return callServices().then(function(services) {
				var runs = list.filter(function(name) {
					return isRunning(services, name);
				});
				var idle = list.filter(function(name) {
					return runs.indexOf(name) < 0;
				});

				if (runs.length)
					notify(label(runs) + ": " + _("configuration saved and applied."));

				return idle.length ? tellStopped(idle) : done;
			}, function() {
				notify(label(list) + ": " + _("configuration saved") + ".");
				return false;
			});
		};

		return callServices().catch(untold).then(function(services) {
			var ran;
			var stopped;

			if (services.unanswered)
				return tellSaved(onlySaved(services), onlySwitched(services));

			ran = Object.keys(services).filter(function(name) {
				return isRunning(services, name);
			});
			stopped = names.filter(function(name) {
				return ran.indexOf(name) < 0 && (switched || []).indexOf(name) < 0;
			});

			/* A reload would start a Kea that does not run, and is for nothing with none of these. */
			if (!ran.length || (names.length && stopped.length === names.length && !switched))
				return Promise.all([
					changes.refresh(),
					ran.length && !alone ? self.getPair() : null
				]).then(function(data) {
					var waiting = data[0] || [];
					var known = notApplied(data[1]).filter(function(name) {
						return stopped.indexOf(name) < 0;
					});
					var others;

					if (!ran.length || alone || !(waiting.length || known.length))
						return stopped.length ? tellStopped(stopped) : self.tellNothingWaits(services);

					/* One that was switched on before is among what waits, and is told with it. */
					others = stopped.filter(function(name) {
						return !waiting.some(function(item) {
							return item.name === name && item.kind === "on";
						});
					});

					return self.applyWaiting().then(function(done) {
						return others.length ? tellSince(others, done) : done;
					});
				});

			if (stopped.length)
				tellStopped(stopped);

			names = names.filter(function(name) {
				return stopped.indexOf(name) < 0;
			});

			return self.reloadKea("reload", warnings, true).then(function(result) {
				var note;

				if (result && result.later)
					return later();

				if (result && result.stopped) {
					if (switched)
						notify(_("Kea service settings saved. Start Kea manually when ready."));

					return switched && !filesOf(names).length ? false : tellStopped(filesOf(names));
				}

				if (result && result.unanswered)
					return tellSaved(onlySaved(result), onlySwitched(result));

				if (!result || !result.result)
					return tellSaved(_("configuration saved, but the reload failed."), _("Kea service settings saved, but the reload failed."));

				/* However the daemons fare: it warns when ha-cluster failed. */
				note = clusterNote(result);

				/* What there is to say of those was said. */
				names = names.filter(function(name) {
					return (result.left || []).indexOf(name) < 0;
				});

				return self.settled(label(names)).then(function(after) {
					var failed;
					var off;

					if (!after)
						return false;

					/* One that is switched off does not run any more, as the user wants it. */
					off = names.filter(function(name) {
						return !isEnabled(after, name) && !isRunning(after, name);
					});

					if (off.length)
						notify(label(off) + ": " + _("configuration saved. The daemon is switched off and does not run any more."));

					names = names.filter(function(name) {
						return off.indexOf(name) < 0;
					});

					/* The reload was for every daemon, also for those that nobody asked for. */
					failed = names.concat(ran.concat(result.started || []).filter(function(name, at, all) {
						return names.indexOf(name) < 0 && all.indexOf(name) === at && isEnabled(after, name);
					})).filter(function(name) {
						return !isRunning(after, name);
					});

					if (!failed.length) {
						if (names.length || (!off.length && !(result.left || []).length)) {
							notify(label(names) + ": " + _("configuration saved and applied.") + note);
							note = "";
						}

						return !(result.left || []).length;
					}

					self.tellIdle(failed, "reload");
					return false;
				}).then(function(done) {
					/* None of what was said has it. */
					if (note)
						notify(note.trim());

					/* For what else the page shows of the daemons */
					document.dispatchEvent(new CustomEvent("kea-applied"));

					return done;
				});
			});
		});
	},

	/*
	 * Save for a view, one at a time: a second click while the first one is at
	 * work is the same click. Save & Apply after a Save waits for it, and has its
	 * turn then.
	 *
	 * The page takes no input meanwhile. It shows the saved file in the end, and
	 * what was typed since the click would be gone without a word.
	 */
	saveOnce: function(view, apply, save) {
		var running = view.keaSaving;
		var entry = { apply: apply };
		var done = function() {
			if (view.keaSaving === entry) {
				view.keaSaving = null;
				entry.release();
			}
		};

		if (running && (running.apply || !apply))
			return running.promise;

		entry.release = running ? running.release : holdPage();
		entry.promise = Promise.resolve(running ? running.promise.catch(function() {}) : null).then(save);
		entry.promise.then(done, done);
		view.keaSaving = entry;

		return entry.promise;
	}
});
