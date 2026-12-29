"use strict";
"require rpc";
"require view";
"require ui";
"require network";
"require kea.backend as backend";
"require kea.pairbox as pairbox";
"require kea.leasetable as leasetable";

/* How many leases of each protocol the page shows; the Leases page has all. */
var LEASES_SHOWN = 10;

/* How many messages of the system log the page shows. */
var LOG_LINES = 30;

var SEVERITY_STYLE = {
	WARN: "color: #7a5a00; font-weight: 600",
	ERROR: "color: #7a1f1f; font-weight: 600",
	FATAL: "color: #7a1f1f; font-weight: 600"
};

var callStatus = rpc.declare({
	object: "luci.kea",
	method: "getStatus",
	expect: { status: {} },
	reject: true
});

var callValidate = rpc.declare({
	object: "luci.kea",
	method: "validate",
	expect: { validation: {} },
	reject: true
});

/* How the state of a running daemon is set off, by its level. */
var DAEMON_STYLE = {
	bad: "color: #7a1f1f; font-weight: 600",
	wait: "color: #7a5a00; font-weight: 600"
};

/* The daemons in the order of the page, by their name in the backend. */
var DAEMONS = [ "dhcp4", "dhcp6", "dhcp_ddns", "ctrl_agent" ];

/* "status" is null when the router did not tell: that is no "No". */
function boolLabel(status, value) {
	return !status ? _("unknown") : value ? _("Yes") : _("No");
}

/*
 * The log files the daemons are configured to write, which the list of
 * messages below cannot show: one sentence per file.
 */
function logFileNotes(outputs) {
	var notes = [];

	DAEMONS.forEach(function(name) {
		(outputs[name] || []).forEach(function(output) {
			if (output.kind !== "file")
				return;

			notes.push(output.lost ?
				_("%s writes its log to the file %s. The directory of the file does not exist, so these messages are lost.")
					.format(backend.daemonName(name), output.path) :
				_("%s writes its log to the file %s, not to the system log.")
					.format(backend.daemonName(name), output.path));
		});
	});

	return notes;
}

function objectTable(rows) {
	return E("table", { "class": "table" }, rows.map(function(row) {
		return E("tr", { "class": "tr" }, [
			E("td", { "class": "td left", "style": "width: 35%" }, [ row[0] ]),
			E("td", { "class": "td left" }, [ row[1] ])
		]);
	}));
}

function renderObjectTable(title, rows) {
	return E("div", { "class": "cbi-section" }, [
		E("h3", title),
		objectTable(rows)
	]);
}

/* What a part of the page shows until its data has arrived. */
function loading() {
	return E("p", { "class": "kea-loading" }, E("em", { "class": "spinning" }, _("Loading…")));
}

return view.extend({
	/* A read-only page: no Save / Apply / Reset footer. */
	handleSave: null,
	handleSaveApply: null,
	handleReset: null,

	/*
	 * The check of the files and the system log are not waited for: they
	 * take the longest, and fill in their sections once the page is shown.
	 */
	load: function() {
		return Promise.all([
			L.resolveDefault(callStatus(), null),
			backend.getDaemonState(),
			backend.getLeases(),
			L.resolveDefault(network.getHostHints(), null)
		]);
	},

	renderLeases: function(leases, hints) {
		var self = this;
		var tables = leasetable.render(leases, hints, {
			limit: LEASES_SHOWN,
			refresh: function() {
				return Promise.all([
					backend.getLeases(),
					L.resolveDefault(network.getHostHints(), null)
				]).then(function(data) {
					/* Without an answer they stay as they were. */
					if (data[0])
						self.renderLeases(data[0], data[1]);
				});
			}
		});

		if (!leases) {
			this.leaseNode.replaceChildren(backend.noAnswer());
			return;
		}

		this.leaseNode.replaceChildren(
			E("div", { "class": "cbi-section-descr" }, [
				_("In use: %d DHCPv4 and %d DHCPv6 leases.").format(leasetable.countActive(leases, "dhcp4"), leasetable.countActive(leases, "dhcp6")),
				" ",
				E("a", { "href": L.url("admin/services/kea/leases") }, _("All leases"))
			]),
			tables || E("p", {}, E("em", {}, _("Kea keeps no leases yet.")))
		);
	},

	renderLog: function(log) {
		var titles = [ _("Time"), _("Daemon"), _("Severity"), _("Message") ];
		var lines = log.lines || [];
		var notes = logFileNotes(log.outputs || {});
		var nodes = [];

		if (log.unavailable) {
			this.logNode.replaceChildren(E("p", {},
				_("Log messages are unavailable. Reading the system log requires permission to view raw Kea configuration.")));
			return;
		}

		if (log.unanswered) {
			this.logNode.replaceChildren(backend.noAnswer());
			return;
		}

		if (notes.length)
			nodes.push(E("div", { "class": "alert-message warning kea-log-outputs" }, [
				E("ul", {}, notes.map(function(note) {
					return E("li", {}, [ note ]);
				})),
				E("p", {}, _("Messages appear here when the loggers of a daemon write to syslog. For the DHCP daemons that is the field Log Output on the Global settings tab of their page; for the others it is the output of the loggers on the Configuration page."))
			]));

		if (!lines.length) {
			nodes.push(E("p", {},
				_("No Kea messages in the system log. They arrive there when a daemon has been started since the last boot and its loggers write to syslog or to the standard output.")));
			this.logNode.replaceChildren.apply(this.logNode, nodes);
			return;
		}

		nodes.push(E("table", { "class": "table kea-log" }, [
			E("thead", {}, E("tr", { "class": "tr table-titles" }, titles.map(function(title) {
				return E("th", { "class": "th left" }, title);
			}))),
			E("tbody", {}, lines.map(function(line) {
				return E("tr", { "class": "tr" }, [
					E("td", { "class": "td left", "style": "white-space: nowrap" }, [ line.time ]),
					E("td", { "class": "td left", "style": "white-space: nowrap" }, [ line.daemon ]),
					E("td", { "class": "td left", "style": SEVERITY_STYLE[line.severity] || "" }, [ line.severity ]),
					E("td", { "class": "td left", "style": "word-break: break-word" }, [ line.text ])
				]);
			}))
		]));

		this.logNode.replaceChildren.apply(this.logNode, nodes);
	},

	/* "validation" is null without an answer. */
	renderValidation: function(validation) {
		var rows = [];

		Object.keys(validation || {}).forEach(function(name) {
			var item = validation[name] || {};
			rows.push([
				name,
				E("span", {}, [
					item.valid ? _("Valid") : _("Invalid"),
					item.valid ? (backend.renderWarnings(item.warnings) || "") : "",
					/* What Kea prints for a file it accepts is of interest only on demand. */
					item.output ? E("details", { "open": item.valid ? null : "open" }, [
						E("summary", { "style": "cursor: pointer" }, _("Output of the check")),
						E("pre", { "style": "white-space: pre-wrap" }, [ item.output ])
					]) : ""
				])
			]);
		});

		this.validationNode.replaceChildren(rows.length ? objectTable(rows) :
			validation ? E("p", _("No validation results are available.")) : backend.noAnswer());
	},

	/* What the running DHCP daemons say about themselves. */
	renderState: function(status, daemons) {
		var told = status || {};
		var daemonRows = [];
		var deaf = [];

		[ "dhcp4", "dhcp6" ].forEach(function(name) {
			var described;

			if (!daemons[name])
				return;

			described = backend.describeDaemon(daemons[name]);

			if (described.level === "bad")
				described.details.concat(described.details.length ? [] : [ described.summary ]).forEach(function(detail) {
					deaf.push(backend.daemonName(name) + ": " + detail);
				});

			daemonRows.push([
				backend.daemonName(name),
				E("div", { "class": "kea-daemon-state kea-daemon-" + described.level }, [
					E("span", { "style": DAEMON_STYLE[described.level] || "" },
						[ _("Running") + ", " + described.summary ])
				].concat(described.details.map(function(detail) {
					return E("div", {}, E("small", {}, [ detail ]));
				})))
			]);
		});

		this.stateNode.replaceChildren(E("div", {}, [
			deaf.length ? E("div", { "class": "alert-message danger kea-not-listening" }, [
				E("p", {}, E("strong", {}, _("Kea is running, but does not serve everywhere it was told to. Clients on the interfaces named here get no answer."))),
				E("div", {}, deaf.map(function(line) {
					return E("p", { "style": "margin: .25rem 0 .25rem 1rem" }, [ line ]);
				})),
				E("p", {}, _("Restart Kea on the Services page to make it try again now; a reload does not. Where the reason is another DHCP server on the interface, switch off its DHCP there first: the Services page shows what dnsmasq and odhcpd serve. To make Kea wait for its interface at every boot, set Socket Retries on the Global settings tab of the DHCPv4 and DHCPv6 pages. An interface that has no address is reported like this as well, for example when Kea is told to listen on all interfaces; take it out of the list."))
			]) : "",

			renderObjectTable(_("Runtime"), [
				[ _("Kea version"), told.version || _("unknown") ],
				[ _("Init script installed"), boolLabel(status, told.init_installed) ],
				[ _("Init autostart enabled"), boolLabel(status, told.init_enabled) ]
			].concat(daemonRows))
		]));
	},

	render: function(data) {
		var self = this;
		var status = data[0];
		var binaries = (status || {}).binaries || {};
		var hooks = (status || {}).hooks || {};
		var configs = (status || {}).configs || {};
		this.pairNode = E("div", { "class": "kea-overview-pair" });
		pairbox.mount(this.pairNode, true);
		this.stateNode = E("div", { "class": "kea-overview-state" });
		this.renderState(status, data[1] || {});
		/* The dialog at the top of the page may have started or stopped a daemon. */
		document.addEventListener("kea-applied", function() {
			backend.getDaemonState().then(function(daemons) {
				/* Without an answer it stays as it was. */
				if (daemons)
					self.renderState(status, daemons);
			});
		});
		this.logNode = E("div", {}, loading());
		this.validationNode = E("div", {}, loading());
		this.leaseNode = E("div", { "class": "kea-overview-leases" });
		this.renderLeases(data[2], data[3]);

		L.resolveDefault(callValidate(), null).then(function(validation) {
			self.renderValidation(validation);
		});

		backend.getLog(LOG_LINES).then(function(log) {
			self.renderLog(log);
		});

		return E("div", {}, [
			E("h2", _("Kea DHCP")),
			E("p", _("Manage ISC Kea DHCP services, configuration, reservations, and dnsmasq static lease imports.")),
			this.pairNode,
			status && data[1] ? "" : backend.noAnswer(),
			backend.setupNote(status) || "",

			this.stateNode,

			E("div", { "class": "cbi-section" }, [
				E("h3", _("Leases")),
				this.leaseNode
			]),

			renderObjectTable(_("Installed Components"), [
				[ "kea-dhcp4", boolLabel(status, binaries.dhcp4 && binaries.dhcp4.installed) ],
				[ "kea-dhcp6", boolLabel(status, binaries.dhcp6 && binaries.dhcp6.installed) ],
				[ "kea-dhcp-ddns", boolLabel(status, binaries.dhcp_ddns && binaries.dhcp_ddns.installed) ],
				[ "kea-ctrl-agent", boolLabel(status, binaries.ctrl_agent && binaries.ctrl_agent.installed) ],
				[ "kea-lfc", boolLabel(status, binaries.lfc && binaries.lfc.installed) ],
				[ "kea-shell", boolLabel(status, binaries.shell && binaries.shell.installed) ],
				[ "HA hook", boolLabel(status, hooks.ha) ],
				[ "Lease commands hook", boolLabel(status, hooks.lease_cmds) ]
			]),

			renderObjectTable(_("Configuration Files"), [
				[ "kea-dhcp4.conf", boolLabel(status, configs.dhcp4 && configs.dhcp4.exists) ],
				[ "kea-dhcp6.conf", boolLabel(status, configs.dhcp6 && configs.dhcp6.exists) ],
				[ "kea-dhcp-ddns.conf", boolLabel(status, configs.dhcp_ddns && configs.dhcp_ddns.exists) ],
				[ "kea-ctrl-agent.conf", boolLabel(status, configs.ctrl_agent && configs.ctrl_agent.exists) ]
			]),

			E("div", { "class": "cbi-section" }, [
				E("h3", _("Validation")),
				this.validationNode
			]),

			E("div", { "class": "cbi-section" }, [
				E("h3", _("Recent Log Messages")),
				E("div", { "class": "cbi-section-descr" },
					_("The last messages of the Kea daemons in the system log.")),
				this.logNode,
				E("div", { "class": "right", "style": "margin-top: .5rem" }, E("button", {
					"class": "btn cbi-button cbi-button-reload",
					"click": function(ev) {
						ev.preventDefault();

						return backend.getLog(LOG_LINES).then(function(log) {
							self.renderLog(log);
						});
					}
				}, _("Refresh")))
			])
		]);
	}
});

