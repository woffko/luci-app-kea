"use strict";
"require rpc";
"require view";
"require ui";
"require kea.backend as backend";
"require kea.changes as changes";
"require kea.pairbox as pairbox";

var callStatus = rpc.declare({
	object: "luci.kea",
	method: "getStatus",
	expect: { status: {} },
	reject: true
});

var callServices = rpc.declare({
	object: "luci.kea",
	method: "getServices",
	expect: { services: {} },
	reject: true
});

var callSetService = rpc.declare({
	object: "luci.kea",
	method: "setService",
	params: [ "name", "enabled" ],
	expect: { result: false },
	reject: true
});

var callInitAction = rpc.declare({
	object: "luci.kea",
	method: "setInitAction",
	params: [ "action" ],
	expect: { "": {} },
	reject: true
});

var callConflictAction = rpc.declare({
	object: "luci.kea",
	method: "setConflictAction",
	params: [ "name", "action" ],
	expect: { result: false },
	reject: true
});

var SERVICE_ORDER = [
	{
		name: "dhcp4",
		title: "DHCPv4 server",
		binary: "dhcp4",
		config: "dhcp4",
		process: "kea-dhcp4"
	},
	{
		name: "dhcp6",
		title: "DHCPv6 server",
		binary: "dhcp6",
		config: "dhcp6",
		process: "kea-dhcp6"
	},
	{
		name: "dhcp_ddns",
		title: "DHCP DDNS",
		binary: "dhcp_ddns",
		config: "dhcp_ddns",
		process: "kea-dhcp-ddns"
	},
	{
		name: "ctrl_agent",
		title: "Control Agent",
		binary: "ctrl_agent",
		config: "ctrl_agent",
		process: "kea-ctrl-agent"
	}
];

var CONFLICT_SERVICES = [
	{
		name: "dnsmasq",
		title: "dnsmasq",
		description: _("OpenWrt DHCP/DNS service")
	},
	{
		name: "odhcpd",
		title: "odhcpd",
		description: _("OpenWrt IPv6 RA/DHCPv6 service")
	}
];

function badge(active, text, mutedText) {
	var color = active ? "#1f7a1f" : "#7a1f1f";
	var background = active ? "#e8f6e8" : "#f8e8e8";

	return E("span", {
		"style": "display:inline-block; min-width:6.5em; text-align:center; padding:.15rem .45rem; border-radius:.35rem; color:" + color + "; background:" + background + "; font-weight:600"
	}, active ? text : mutedText);
}

/* The same for what the router told, and "unknown" for what it did not. */
function knownBadge(known, active, text, mutedText) {
	return known ? badge(active, text, mutedText) : neutralBadge(_("unknown"));
}

function neutralBadge(text) {
	return E("span", {
		"style": "display:inline-block; min-width:6.5em; text-align:center; padding:.15rem .45rem; border-radius:.35rem; color:#555; background:#eee; font-weight:600"
	}, text);
}

function actionButton(title, action, buttonClass, handler) {
	return E("button", {
		"class": "btn cbi-button " + buttonClass,
		"click": ui.createHandlerFn(null, function() {
			return handler(action);
		})
	}, title);
}

function boolValue(value) {
	return value === true || value === 1 || value === "1";
}

/*
 * What dnsmasq or odhcpd is configured to serve, as the lines of a table
 * cell. DHCP, the part that competes with Kea, is set in bold.
 */
function servesLines(name, serves) {
	var lines = [];
	var add = function(label, interfaces, competes) {
		if ((interfaces || []).length)
			lines.push(E("div", { "style": competes ? "font-weight: 600" : "" },
				[ label + ": " + interfaces.join(", ") ]));
	};

	if (!serves)
		return [ "-" ];

	add("DHCPv4", serves.dhcp4, true);
	add("DHCPv6", serves.dhcp6, true);
	add(_("Router advertisements"), serves.ra, false);

	if (name === "dnsmasq" && serves.dns)
		lines.push(E("div", {}, "DNS"));

	return lines.length ? lines : [ _("Nothing") ];
}

function hasOwn(object, key) {
	return Object.prototype.hasOwnProperty.call(object || {}, key);
}

function hasAnyRunningService(services) {
	var i, item;

	for (i = 0; i < SERVICE_ORDER.length; i++) {
		item = services[SERVICE_ORDER[i].name] || {};
		if (boolValue(item.running))
			return true;
	}

	return false;
}

/* "services" and "status" are null as long as the router did not tell them. */
function serviceRow(serviceDef, services, status, self) {
	var service = (services || {})[serviceDef.name] || {};
	var binaries = (status || {}).binaries || {};
	var configs = (status || {}).configs || {};
	var binary = binaries[serviceDef.binary] || {};
	var config = configs[serviceDef.config] || {};
	var configured = service.section ? true : false;
	var enabled = self.effectiveServiceEnabled(serviceDef.name);
	var changed = self.hasPendingService(serviceDef.name);
	var running = boolValue(service.running);
	var state = running ? (self.daemons || {})[serviceDef.name] : null;
	var described = state ? backend.describeDaemon(state) : null;
	var runtime = [ knownBadge(services, running, _("Running"), _("Stopped")) ];
	var checkbox;

	/* "Running" is what procd knows. Whether its sockets are open, only the daemon knows. */
	if (described) {
		if (described.level === "bad")
			runtime.push(" ", badge(false, "", _("Socket error")));
		else if (described.level === "wait")
			runtime.push(" ", neutralBadge(_("Not ready")));

		runtime.push(E("div", { "class": "kea-daemon-state kea-daemon-" + described.level },
			[ E("small", {}, [ described.summary ]) ].concat(described.details.map(function(detail) {
				return E("div", {}, E("small", {}, [ detail ]));
			}))));
	}

	checkbox = E("input", {
		"type": "checkbox",
		"checked": enabled ? "checked" : null,
		"disabled": configured ? null : "disabled",
		"change": function(ev) {
			self.setPendingService(serviceDef.name, ev.target.checked);
		}
	});

	return E("tr", { "class": "tr" }, [
		E("td", { "class": "td left" }, [
			E("strong", {}, _(serviceDef.title)),
			E("br"),
			E("small", {}, [ serviceDef.process ])
		]),
		E("td", { "class": "td left" }, knownBadge(status, binary.installed, _("Installed"), _("Missing"))),
		E("td", { "class": "td left" }, knownBadge(status, config.exists, _("Present"), _("Missing"))),
		E("td", { "class": "td left" }, configured ? E("label", {}, [
			checkbox,
			" ",
			enabled ? _("Enabled") : _("Disabled"),
			changed ? E("em", { "style": "margin-left:.35rem" }, _("pending")) : ""
		]) : neutralBadge(services ? _("Not configured") : _("unknown"))),
		E("td", { "class": "td left" }, runtime),
		E("td", { "class": "td left" }, [ service.section || "-" ])
	]);
}

return view.extend({
	load: function() {
		return Promise.all([
			L.resolveDefault(callStatus(), null),
			L.resolveDefault(callServices(), null),
			backend.getDaemonState()
		]);
	},

	refresh: function() {
		var self = this;

		return Promise.all([
			L.resolveDefault(callStatus(), null),
			L.resolveDefault(callServices(), null),
			backend.getDaemonState()
		]).then(function(data) {
			/* Without an answer all stays as it was: "Stopped" or "Missing" would be a guess. */
			self.answered = !!data[1];
			self.unanswered = !data[0] || !data[1] || !data[2];
			self.status = data[0] || self.status;
			self.services = data[1] || self.services;
			self.daemons = data[1] && data[2] || self.daemons;

			/* What the router has by now is no change any more. */
			Object.keys(data[1] ? self.pendingServices || {} : {}).forEach(function(name) {
				if (boolValue(self.pendingServices[name]) === boolValue((self.services[name] || {}).enabled))
					delete self.pendingServices[name];
			});

			self.renderContent();
		});
	},

	hasPendingService: function(name) {
		return hasOwn(this.pendingServices, name);
	},

	effectiveServiceEnabled: function(name) {
		var service = (this.services || {})[name] || {};

		if (this.hasPendingService(name))
			return boolValue(this.pendingServices[name]);

		return boolValue(service.enabled);
	},

	setPendingService: function(name, enabled) {
		var service = (this.services || {})[name] || {};
		var original = boolValue(service.enabled);

		if (!this.pendingServices)
			this.pendingServices = {};

		if (boolValue(enabled) === original)
			delete this.pendingServices[name];
		else
			this.pendingServices[name] = boolValue(enabled);

		this.renderContent();
	},

	savePendingServices: function(silent) {
		var self = this;
		var pending = Object.assign({}, this.pendingServices);
		var names = Object.keys(pending);

		if (!names.length) {
			if (!silent)
				ui.addNotification(null, E("p", _("No Kea service setting changes to save.")), "info");
			return Promise.resolve(false);
		}

		return Promise.all(names.map(function(name) {
			return callSetService(name, boolValue(pending[name])).catch(backend.unanswered);
		})).then(function(results) {
			/* The daemons by what became of their switch: one may be refused, and another one saved without an answer. */
			var failed = {};

			names.forEach(function(name, at) {
				var result = results[at];
				var says = result && result.unanswered ? result.error : _("Failed to save one or more Kea service settings.");

				if (result !== true)
					failed[says] = (failed[says] || []).concat(backend.daemonName(name));
			});

			if (Object.keys(failed).length) {
				ui.addNotification(null, Object.keys(failed).map(function(says) {
					return E("p", {}, [ failed[says].join(", ") + ": " + says ]);
				}), "danger");

				/* The others are saved, and one without an answer may be. */
				return Promise.all([ changes.refresh(), self.refresh() ]).then(function() {
					return false;
				});
			}

			/* Not one that was set again since. */
			names.forEach(function(name) {
				if (self.pendingServices[name] === pending[name])
					delete self.pendingServices[name];
			});

			return Promise.all([ changes.refresh(), self.refresh() ]).then(function(data) {
				self.waiting = data[0];

				if (!silent)
					ui.addNotification(null, E("p", {}, [ self.toldOfSwitches(data[0]) ]), "info");

				return true;
			});
		});
	},

	/*
	 * What the switches that were saved need to come into force. "waiting" is what
	 * changes.refresh() gave: null without an answer.
	 */
	toldOfSwitches: function(waiting) {
		if (!waiting || waiting.some(function(item) {
			return item.kind !== "file";
		}))
			return _("Kea service settings saved, not applied yet. Apply them with Save & Apply, or with Unsaved Changes at the top of the page.");

		/* Every switch is as it was when Kea was started, or Kea is stopped and its next start goes by them. */
		if (!this.answered)
			return _("Kea service settings saved.");

		if (!hasAnyRunningService(this.services))
			return _("Kea service settings saved. Start Kea manually when ready.");

		/* One that ended by itself waits for nothing, and a reload does not start it. */
		return backend.idleServices(this.services) ?
			_("Kea service settings saved. %s is switched on and does not run: restart Kea to start it.").format(backend.idleServices(this.services)) :
			_("Kea service settings saved. Kea runs with them already.");
	},

	handleSave: function() {
		return backend.saveOnce(this, false, this.savePendingServices.bind(this, false));
	},

	handleSaveApply: function() {
		return backend.saveOnce(this, true, this.saveAndApply.bind(this));
	},

	saveAndApply: function() {
		var self = this;

		/* What was saved before may still wait to be applied. */
		if (!Object.keys(this.pendingServices || {}).length)
			return backend.applyWaiting().then(function() {
				return self.refresh();
			});

		return this.savePendingServices(true).then(function(saved) {
			/* The reason was told. */
			if (!saved)
				return;

			/* As it is now: a restart would start a Kea that was stopped meanwhile. */
			if (!self.answered || !hasAnyRunningService(self.services)) {
				ui.addNotification(null, E("p", {}, [ self.toldOfSwitches(self.answered ? [] : null) ]), "info");
				return;
			}

			return self.nothingWaits().then(function(nothing) {
				if (!nothing)
					return self.handleInitAction("restart", true);

				ui.addNotification(null, E("p", {}, [ self.toldOfSwitches([]) ]), "info");
			});
		});
	},

	/*
	 * Whether the switches were set back to what Kea runs with, and nothing else
	 * waits: a restart would be for nothing. Without an answer nobody knows.
	 */
	nothingWaits: function() {
		if (!this.waiting || this.waiting.length || backend.idleServices(this.services))
			return Promise.resolve(false);

		/* On a node of a pair the service may know of a change nobody made on a page. */
		return backend.askPair().then(function(state) {
			return !backend.notApplied(state).length;
		}, function() {
			return false;
		});
	},

	handleReset: function() {
		this.pendingServices = {};
		return this.refresh();
	},

	/* "switches" says that this is to apply the switches that were just saved. */
	handleInitAction: function(action, switches) {
		var self = this;
		/* Only these have Kea read its files, and there is nothing to ask before the others. */
		var reads = [ "start", "reload", "restart" ].indexOf(action) >= 0;

		return (reads ? backend.reloadKea(action, null, switches) :
			callInitAction(action).catch(backend.unanswered)).then(function(result) {
			var listed = changes.refresh();

			/* The switches may be as Kea runs all the same, when it was to be started for something else. */
			if (result && result.later) {
				return Promise.all([ listed, self.refresh() ]).then(function(data) {
					if (switches)
						backend.notify(self.toldOfSwitches(data[0]));
				});
			}

			/* Somebody stopped Kea while the user was asked. */
			if (result && result.stopped) {
				return self.refresh().then(function() {
					backend.notify(switches ? self.toldOfSwitches(self.answered ? [] : null) :
						_("The service is not running; start it from the Services page."));
				});
			}

			if (!result || !result.result) {
				/* The switches were saved right before, and nobody has told that yet. */
				ui.addNotification(null, E("p", [ result && result.unanswered ? (switches ? backend.onlySwitched(result) : result.error) :
					switches ? _("Kea service settings saved, but the restart failed.") : _("Kea init action failed.") ]), "danger");
				return self.refresh();
			}

			return (reads ? backend.settled("Kea") : Promise.resolve({})).then(function(services) {
				var left = (result.left || []).length > 0;
				var idle = backend.idle(services);
				var says = backend.clusterNote(result);

				/* It is not completed for one that does not run, nor when nobody knows. */
				if (idle.length)
					backend.tellIdle(idle, action);

				/* After a reload the user was told already which daemons go on as before. */
				else if (services && (action !== "reload" || !left))
					says = _("Kea init action completed.") + says;

				if (says)
					ui.addNotification(null, E("p", [ says.trim() ]), "info");

				/* No restart follows a Start. */
				if (action === "start" && left)
					backend.tellLeft(result.left);

				return self.refresh();
			});
		});
	},

	handleConflictAction: function(name, action) {
		var self = this;

		return callConflictAction(name, action).catch(backend.unanswered).then(function(result) {
			if (result !== true) {
				ui.addNotification(null, E("p", {}, [ result && result.unanswered ? result.error : _("Service action failed.") ]), "danger");
				return self.refresh();
			}

			ui.addNotification(null, E("p", _("Service action completed.")), "info");
			return self.refresh();
		});
	},

	renderInitSection: function() {
		var known = this.status;
		var status = known || {};
		var initInstalled = boolValue(status.init_installed);
		var initEnabled = boolValue(status.init_enabled);
		var anyRunning = hasAnyRunningService(this.services || {});
		var actions;

		actions = [
			actionButton(_("Start"), "start", "cbi-button-apply", this.handleInitAction.bind(this)),
			" ",
			actionButton(_("Stop"), "stop", "cbi-button-negative", this.handleInitAction.bind(this)),
			" ",
			actionButton(_("Restart"), "restart", "cbi-button-reload", this.handleInitAction.bind(this)),
			" ",
			actionButton(_("Reload"), "reload", "cbi-button-neutral", this.handleInitAction.bind(this)),
			" ",
			initEnabled ?
				actionButton(_("Disable autostart"), "disable", "cbi-button-negative", this.handleInitAction.bind(this)) :
				actionButton(_("Enable autostart"), "enable", "cbi-button-apply", this.handleInitAction.bind(this))
		];

		return E("div", { "class": "cbi-section" }, [
			!this.unanswered ? "" : E("p", { "class": "alert-message warning kea-unanswered" },
				_("The router gave no answer in time. What is shown here of the services may not be so: load the page again in a moment.")),
			E("h3", _("Init Service")),
			E("table", { "class": "table" }, [
				E("tr", { "class": "tr table-titles" }, [
					E("th", { "class": "th left" }, _("Service")),
					E("th", { "class": "th left" }, _("Installed")),
					E("th", { "class": "th left" }, _("Autostart")),
					E("th", { "class": "th left" }, _("Runtime")),
					E("th", { "class": "th left" }, _("Actions"))
				]),
				E("tr", { "class": "tr" }, [
					E("td", { "class": "td left" }, [
						E("strong", {}, "kea"),
						E("br"),
						E("small", {}, "/etc/init.d/kea")
					]),
					E("td", { "class": "td left" }, knownBadge(known, initInstalled, _("Installed"), _("Missing"))),
					E("td", { "class": "td left" }, knownBadge(known, initEnabled, _("Enabled"), _("Disabled"))),
					E("td", { "class": "td left" }, knownBadge(this.services, anyRunning, _("Running"), _("Stopped"))),
					E("td", { "class": "td left" }, initInstalled ? actions : neutralBadge(known ? _("Unavailable") : _("unknown")))
				])
			])
		]);
	},

	renderConflictSection: function() {
		var self = this;
		var known = this.status;
		var conflicts = (known || {}).conflicts || {};
		var rows;

		rows = CONFLICT_SERVICES.map(function(serviceDef) {
			var service = conflicts[serviceDef.name] || {};
			var installed = boolValue(service.installed);
			var enabled = boolValue(service.enabled);
			var running = boolValue(service.running);
			var actions = [];

			/*
			 * No Stop and no Disable: dnsmasq is the DNS server of most
			 * routers, odhcpd sends the IPv6 router advertisements. Their DHCP
			 * is switched off per interface, on LuCI's own page.
			 */
			if (installed) {
				actions.push(
					running ?
						actionButton(_("Restart"), "restart", "cbi-button-reload", function(action) {
							return self.handleConflictAction(serviceDef.name, action);
						}) :
						actionButton(_("Start"), "start", "cbi-button-apply", function(action) {
							return self.handleConflictAction(serviceDef.name, action);
						})
				);

				if (!enabled)
					actions.push(" ", actionButton(_("Enable autostart"), "enable", "cbi-button-apply", function(action) {
						return self.handleConflictAction(serviceDef.name, action);
					}));
			}

			return E("tr", { "class": "tr" }, [
				E("td", { "class": "td left" }, [
					E("strong", {}, [ serviceDef.title ]),
					E("br"),
					E("small", {}, [ serviceDef.description ])
				]),
				E("td", { "class": "td left" }, knownBadge(known, installed, _("Installed"), _("Missing"))),
				E("td", { "class": "td left" }, knownBadge(known, enabled, _("Enabled"), _("Disabled"))),
				E("td", { "class": "td left" }, knownBadge(known, running, _("Running"), _("Stopped"))),
				E("td", { "class": "td left kea-serves" }, installed ? servesLines(serviceDef.name, service.serves) : "-"),
				E("td", { "class": "td left" }, installed ? actions : neutralBadge(known ? _("Unavailable") : _("unknown")))
			]);
		});

		return E("div", { "class": "cbi-section" }, [
			E("h3", _("Potential Conflicts")),
			E("p", {}, [
				_("Kea and the OpenWrt DHCP services should not answer the same clients at the same time. The table shows what each service is configured to serve, from /etc/config/dhcp. dnsmasq is usually the DNS server of the router as well, and odhcpd sends the IPv6 router advertisements, so this page does not stop them or take them out of the boot sequence. Switch their DHCP off for the interfaces Kea serves instead, once the Kea configuration is ready:"),
				" ",
				E("a", { "href": L.url("admin/network/network") }, _("Network > Interfaces")),
				" ",
				_("(Edit, then DHCP Server).")
			]),
			E("table", { "class": "table kea-conflicts" }, [
				E("tr", { "class": "tr table-titles" }, [
					E("th", { "class": "th left" }, _("Service")),
					E("th", { "class": "th left" }, _("Installed")),
					E("th", { "class": "th left" }, _("Autostart")),
					E("th", { "class": "th left" }, _("Runtime")),
					E("th", { "class": "th left" }, _("Configured to serve")),
					E("th", { "class": "th left" }, _("Actions"))
				])
			].concat(rows))
		]);
	},

	renderServiceSection: function() {
		var self = this;
		var rows = SERVICE_ORDER.map(function(serviceDef) {
			return serviceRow(serviceDef, self.services, self.status, self);
		});

		return E("div", { "class": "cbi-section" }, [
			E("h3", _("Kea Components")),
			E("table", { "class": "table" }, [
				E("tr", { "class": "tr table-titles" }, [
					E("th", { "class": "th left" }, _("Component")),
					E("th", { "class": "th left" }, _("Binary")),
					E("th", { "class": "th left" }, _("Config")),
					E("th", { "class": "th left" }, _("Enabled")),
					E("th", { "class": "th left" }, _("Runtime")),
					E("th", { "class": "th left" }, _("UCI section"))
				])
			].concat(rows))
		]);
	},

	renderContent: function() {
		var container = document.querySelector("#kea-services-content");

		if (!container)
			return;

		container.replaceChildren(
			this.renderInitSection(),
			this.renderConflictSection(),
			this.renderServiceSection()
		);
	},

	render: function(data) {
		this.status = data[0];
		this.answered = !!data[1];
		this.unanswered = !data[0] || !data[1] || !data[2];
		this.services = data[1];
		this.daemons = data[2] || {};
		this.pendingServices = {};
		this.pairNode = E("div", {});
		pairbox.mount(this.pairNode);
		/* The dialog at the top of the page may have started or stopped a daemon. */
		document.addEventListener("kea-applied", this.refresh.bind(this));

		return E("div", {}, [
			E("h2", _("Kea Services")),
			backend.setupNote(this.status) || "",
			this.pairNode,
			E("div", { "id": "kea-services-content" }, [
				this.renderInitSection(),
				this.renderConflictSection(),
				this.renderServiceSection()
			])
		]);
	}
});
