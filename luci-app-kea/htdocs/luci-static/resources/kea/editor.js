"use strict";
"require baseclass";
"require view";
"require ui";
"require kea.model as model";
"require kea.backend as backend";
"require kea.pairbox as pairbox";
"require kea.dialogs as dialogs";
"require kea.widgets as widgets";
"require kea.ha as haModel";
"require kea.hatab as hatab";

/*
 * Structured subnet editor shared by the DHCPv4 and DHCPv6 pages.
 *
 * The page shows one tab per OpenWrt interface, one per Kea subnet that is
 * not bound to an interface or belongs to a shared network, one for the
 * global settings and, where the hook is available, one for high
 * availability. Inputs write straight into the models of kea.model and
 * kea.ha, which check them and merge the changed values back into the
 * configuration.
 */

var ID_TYPE_LABELS = {
	"hw-address": _("MAC address"),
	"client-id": _("Client ID"),
	"duid": _("DUID"),
	"circuit-id": _("Circuit ID"),
	"flex-id": _("Flex ID")
};

var PAGES = {
	dhcp4: {
		title: _("Kea DHCPv4"),
		enable: _("Enable DHCPv4 server on this interface"),
		unparsable: _("The DHCPv4 config cannot be parsed by the structured editor. Use the Configuration page to fix it.")
	},
	dhcp6: {
		title: _("Kea DHCPv6"),
		enable: _("Enable DHCPv6 server on this interface"),
		unparsable: _("The DHCPv6 config cannot be parsed by the structured editor. Use the Configuration page to fix it.")
	}
};

/* The tab bar entries that are not subnets. */
var GLOBAL = "global";
var HA = "ha";

var field = widgets.field;
var mark = widgets.mark;
var textInput = widgets.textInput;
var checkbox = widgets.checkbox;
var select = widgets.select;
var notice = widgets.notice;
var rowTable = widgets.rowTable;

/*
 * The choices of the log output field: what the form can set, and in front
 * of them what the file had when it was loaded, if that is something else.
 */
function logOutputChoices(global) {
	var initial = global.initial.logOutput;
	var choices = [
		[ "syslog", _("System log") ],
		[ "stdout", _("Standard output, which also reaches the system log") ]
	];

	if (initial === "")
		choices.unshift([ "", _("Not set: standard output, which also reaches the system log") ]);
	else if (initial === model.MIXED_OUTPUTS)
		choices.unshift([ initial, _("Several outputs, as they are in the file") ]);
	else if (model.LOG_OUTPUTS.indexOf(initial) < 0)
		choices.unshift([ initial, _("File") + ": " + initial ]);

	return choices;
}

function createView(familyName) {
	var family = model.family(familyName);
	var page = PAGES[familyName];
	var isV4 = familyName === "dhcp4";

	return view.extend({
		load: function() {
			return Promise.all([
				backend.getConfig(familyName),
				backend.getInterfaces(),
				backend.getStatus(),
				backend.getHaNodes()
			]);
		},

		/* Replace the page state with the configuration read from disk. */
		setConfig: function(response) {
			var parsed = model.parseConfig(response.content || "{}");

			/*
			 * No answer came, or the router does not send the file, such as one that is
			 * too large. The form of an empty file is for one that does not exist.
			 */
			this.notSent = response.result === false && !response.missing;
			this.revision = response.revision;
			/* A file with a secret and an error is not shown to who may only read. */
			this.parseError = this.notSent ? response.error || _("Failed to load Kea config.") :
				response.withheld ? response.validation || _("hidden") : parsed.error;
			this.config = parsed.config;
			this.hasComments = parsed.hasComments;
			/* What the file on disk has that Kea will not start with. */
			this.warnings = response.warnings || [];
			this.tabs = this.parseError ? [] : model.buildTabs(familyName, parsed.config, this.interfaces || []);
			this.global = this.parseError ? null : model.buildGlobal(familyName, parsed.config);
			this.ha = this.parseError ? null : haModel.build(familyName, parsed.config);

			if (this.active === HA && !this.showsHa())
				this.active = 0;

			if (this.active !== GLOBAL && this.active !== HA)
				this.active = Math.min(this.active || 0, Math.max(this.tabs.length - 1, 0));
		},

		reload: function() {
			var self = this;

			return backend.getConfig(familyName).then(function(response) {
				self.setConfig(response);
				self.redraw();
			});
		},

		redraw: function() {
			this.renderNotices();
			this.renderTabBar();
			this.renderTab();
		},

		/* ---- notices ---- */

		renderNotices: function() {
			var self = this;
			var nodes = [];
			var samples;

			if (this.notSent) {
				this.noticesNode.replaceChildren(notice("warning", E("p", {}, [ this.parseError ])));
				return;
			}

			if (this.parseError) {
				this.noticesNode.replaceChildren(notice("warning", [
					E("p", [ page.unparsable ]),
					E("pre", { "style": "white-space: pre-wrap" }, [ this.parseError ])
				]));
				return;
			}

			if (!this.interfaces)
				nodes.push(notice("warning", E("p", _("The router gave no answer in time about its interfaces: one that has no subnet yet is missing here. Load the page again in a moment."))));

			if (!this.told)
				nodes.push(notice("warning", E("p", _("The router gave no answer in time about its services: whether OpenWrt serves DHCP on these interfaces, too, is not shown here. Load the page again in a moment."))));

			if (this.warnings.length)
				nodes.push(backend.renderWarnings(this.warnings));

			samples = model.countSamples(familyName, this.config);

			if (samples.subnets + samples.options + samples.classes > 0)
				nodes.push(notice("warning", [
					E("p", _("This configuration still contains example entries shipped with Kea: a subnet from a documentation address range, example global options or an example client class. Example global options are handed to the clients of every subnet that does not override them.")),
					E("button", {
						"class": "btn cbi-button cbi-button-remove",
						"click": function(ev) {
							ev.preventDefault();
							self.removeSamples();
						}
					}, _("Remove example entries"))
				]));

			if (this.hasComments)
				nodes.push(notice("info", E("p", _("The configuration file contains comments. Saving from this page rewrites the file as plain JSON and removes them."))));

			if (model.listensOnAll(familyName, this.config))
				nodes.push(notice("info", E("p", _("Kea is configured to listen on all interfaces (\"*\"). The per-interface checkbox below does not restrict it."))));

			this.noticesNode.replaceChildren.apply(this.noticesNode, nodes);
		},

		/* ---- tab bar ---- */

		/*
		 * The high availability tab is offered when the hook is installed,
		 * or when the file already has an entry for it.
		 */
		showsHa: function() {
			var hooks = this.status.hooks || {};

			return !!this.ha && (!!hooks.ha || this.ha.present);
		},

		renderTabBar: function() {
			var self = this;
			var entry = function(key, label, removed) {
				return E("li", { "class": key === self.active ? "cbi-tab" : "cbi-tab-disabled" }, E("a", {
					"href": "#",
					"style": removed ? "text-decoration: line-through" : null,
					"click": function(ev) {
						ev.preventDefault();
						self.active = key;
						self.renderTabBar();
						self.renderTab();
					}
				}, [ label ]));
			};
			var entries = this.tabs.map(function(tab, index) {
				return entry(index, tab.label, tab.removed);
			});

			if (!this.parseError)
				entries.push(entry(GLOBAL, _("Global settings"), false));

			if (this.showsHa())
				entries.push(entry(HA, _("High availability"), false));

			this.tabBarNode.replaceChildren(
				E("ul", { "class": "cbi-tabmenu" }, entries),
				E("div", { "class": "right", "style": "margin: .5rem 0" }, this.parseError ? "" : E("button", {
					"class": "btn cbi-button",
					"click": function(ev) {
						ev.preventDefault();
						self.showChanges();
					}
				}, _("Show changes")))
			);
		},

		/* ---- a subnet tab ---- */

		/*
		 * OpenWrt answers DHCP on this interface too, and Kea is about to.
		 * Two servers on one network hand out conflicting leases.
		 */
		renderConflict: function(tab, node) {
			var conflicts = this.status.conflicts || {};
			var running = (conflicts.dnsmasq && conflicts.dnsmasq.running) ||
				(conflicts.odhcpd && conflicts.odhcpd.running);

			if (tab.enabled && tab.served && running)
				node.replaceChildren(notice("warning", E("p", _("OpenWrt also serves DHCP on this interface (dnsmasq or odhcpd). Two DHCP servers on one network hand out conflicting leases. Switch DHCP off for this interface in the OpenWrt configuration (Network > Interfaces > DHCP Server) before Kea answers here. The Services page shows what dnsmasq and odhcpd serve."))));
			else
				node.replaceChildren();
		},

		renderFields: function(tab) {
			var self = this;
			var conflictNode = E("div", {});
			var check = function(name) {
				return function() {
					return model.fieldError(familyName, tab, name);
				};
			};
			var input = function(name, placeholder, type) {
				return field(model.label(name), textInput(tab, name, placeholder, type, check(name)));
			};
			var nodes;

			this.renderConflict(tab, conflictNode);

			nodes = [
				conflictNode,
				field(_("Enable"), E("label", {}, [ checkbox(tab, "enabled", function() {
					self.renderConflict(tab, conflictNode);
				}), " ", page.enable ])),
				input("device", "br-lan"),
				input("subnet", isV4 ? "192.168.1.0/24" : "fd00:1234:abcd:1::/64")
			];

			if (isV4)
				nodes.push(
					input("router", "192.168.1.1"),
					input("dnsServers", "192.168.1.1, 1.1.1.1"),
					input("domainName", "lan"),
					input("domainSearch", "lan, example.org")
				);
			else
				nodes.push(
					input("dnsServers", "fd00:1234:abcd:1::1, 2001:4860:4860::8888"),
					input("domainSearch", "lan, example.org")
				);

			nodes.push(
				input("renewTimer", tab.defaults.renewTimer, "number"),
				input("rebindTimer", tab.defaults.rebindTimer, "number")
			);

			if (!isV4)
				nodes.push(input("preferredLifetime", tab.defaults.preferredLifetime, "number"));

			nodes.push(field(model.label("validLifetime"),
				textInput(tab, "validLifetime", tab.defaults.validLifetime, "number", check("validLifetime")),
				_("Timers are in seconds. Empty fields use the global Kea value shown as placeholder.")));

			return nodes;
		},

		renderPools: function(tab) {
			return rowTable({
				name: "kea-pools",
				title: _("Address Pools"),
				titles: [ _("Range or prefix") ],
				rows: tab.pools,
				empty: _("No address pools: Kea hands out no dynamic addresses in this subnet."),
				add: _("Add Pool"),
				create: function() {
					return model.newPool();
				},
				renderRow: function(row) {
					return [ textInput(row, "pool",
						isV4 ? "192.168.1.100 - 192.168.1.199" : "fd00:1234:abcd:1::100 - fd00:1234:abcd:1::ffff",
						null, function() {
							return model.poolError(familyName, tab, row);
						}) ];
				}
			});
		},

		renderPdPools: function(tab) {
			return rowTable({
				name: "kea-pd-pools",
				title: _("Prefix Delegation"),
				titles: [ _("Prefix"), _("Prefix length"), _("Delegated length") ],
				rows: tab.pdPools,
				empty: _("No prefix delegation pools."),
				add: _("Add Prefix Pool"),
				create: function() {
					return model.newPdPool();
				},
				renderRow: function(row) {
					var check = function() {
						return model.pdPoolError(row);
					};

					return [
						textInput(row, "prefix", "fd00:1234:abcd:100::", null, check),
						textInput(row, "prefixLen", "56", "number", check),
						textInput(row, "delegatedLen", "64", "number", check)
					];
				}
			});
		},

		renderOptions: function(rows, description) {
			return rowTable({
				name: "kea-options",
				title: _("Other Options"),
				description: description,
				titles: [ _("Name or code"), _("Value") ],
				rows: rows,
				empty: _("No other options."),
				add: _("Add Option"),
				create: function() {
					return model.newOption();
				},
				renderRow: function(row) {
					return [
						textInput(row, "name", "ntp-servers", null, function() {
							return model.optionError(row);
						}),
						textInput(row, "data", "192.168.1.1")
					];
				}
			});
		},

		/* Open the tab of a subnet at one of its reservations. */
		showReservation: function(tab, row) {
			var node, input;

			this.active = this.tabs.indexOf(tab);
			this.renderTabBar();
			this.renderTab();

			node = this.editorNode.querySelectorAll(".kea-reservations tbody tr")[tab.reservations.indexOf(row)];
			input = node ? node.querySelector(".kea-reserved-address") : null;

			if (input) {
				node.scrollIntoView({ block: "center" });
				input.focus({ preventScroll: true });
			}
		},

		/*
		 * The user has left the address field of a reservation. When the
		 * address belongs to another subnet of the form, offer to move the
		 * reservation there, or, when that subnet already has one for this
		 * client or this address, to go and edit that one. Without a yes
		 * the row stays as typed, marked as wrong. Nothing but the form
		 * changes here.
		 */
		offerMove: function(tab, row) {
			var self = this;
			var move = model.reservationMove(familyName, this.tabs, tab, row);
			var address = isV4 ? row.address : row.addresses;
			var client = row.hostname && row.identity ?
				row.hostname + " (" + row.identity + ")" : row.identity || row.hostname;
			var target, there, found;

			if (!move)
				return Promise.resolve();

			target = move.target;
			there = target.label.indexOf(target.subnet) >= 0 ?
				target.label : target.label + ", " + target.subnet;
			found = move.client || move.holder;

			if (!found)
				return dialogs.ask(_("Move reservation"), [
					E("p", {}, [ _("The address %s is not in this subnet but in %s.").format(address, there) ]),
					E("p", {}, [ client ?
						_("Move the reservation of the client %s to that subnet?").format(client) :
						_("Move the reservation to that subnet?") ]),
					E("p", {}, [ _("The client gets this address only when it is connected to that network. Nothing is written until you save.") ])
				], _("Move"), "positive").then(function(confirmed) {
					if (!confirmed)
						return;

					model.moveReservation(familyName, tab, row, target);
					self.showReservation(target, row);
				});

			return dialogs.ask(move.client ? _("Client already reserved") : _("Address already reserved"), [
				notice("danger", E("p", {}, [ move.client ?
					_("The client %s already has a static reservation in the subnet %s.").format(client, there) :
					_("The address %s is already reserved for another client in the subnet %s.").format(address, there) ])),
				E("p", {}, [ [
					found.hostname, found.identity, isV4 ? found.address : found.addresses,
					found.enabled ? "" : _("not enabled")
				].filter(function(item) {
					return item !== "";
				}).join(", ") ]),
				E("p", {}, [ _("Go to the reservations of that subnet to edit it?") + " " + (move.before !== null ?
					_("The reservation here keeps the address it had.") :
					_("The reservation entered here stays as it is; delete it or change its address before you save.")) ])
			], _("Edit it there"), "positive").then(function(confirmed) {
				if (!confirmed)
					return;

				/* What is left here must not stand in the way of a save. */
				if (move.before !== null)
					row[isV4 ? "address" : "addresses"] = move.before;

				self.showReservation(target, found);
			});
		},

		renderReservations: function(tab) {
			var self = this;
			var titles = [ _("Hostname"), _("Identifier") ];
			var check = function(row, name) {
				return function() {
					return model.reservationError(familyName, tab, row, name);
				};
			};
			var addressInput = function(row, name, placeholder) {
				var input = textInput(row, name, placeholder, null, check(row, name));

				input.classList.add("kea-reserved-address");
				input.addEventListener("change", function() {
					self.offerMove(tab, row);
				});

				return input;
			};

			if (isV4)
				titles.push(_("IPv4 Address"));
			else
				titles.push(_("IPv6 Addresses"), _("Prefixes"));

			titles.push(_("Enabled"));

			return rowTable({
				name: "kea-reservations",
				title: _("Static Reservations"),
				description: _("A reservation that is not enabled is kept in the configuration file but not used by Kea."),
				titles: titles,
				rows: tab.reservations,
				empty: _("No static reservations."),
				add: _("Add Reservation"),
				create: function() {
					return model.newReservation(familyName);
				},
				renderRow: function(row) {
					var identity = textInput(row, "identity", isV4 ? "00:11:22:33:44:55" : "00:03:00:01:...",
						null, check(row, "identity"));
					var cells = [
						textInput(row, "hostname"),
						[
							E("select", {
								"class": "cbi-input-select",
								"change": function(ev) {
									row.type = ev.target.value;

									if (row.identity !== "")
										mark(identity, model.reservationError(familyName, tab, row, "identity"));
								}
							}, family.idTypes.map(function(type) {
								return E("option", {
									"value": type,
									"selected": row.type === type ? "selected" : null
								}, [ ID_TYPE_LABELS[type] ]);
							})),
							" ",
							identity
						]
					];

					if (isV4)
						cells.push(addressInput(row, "address", "192.168.1.10"));
					else
						cells.push(
							addressInput(row, "addresses", "fd00:1234:abcd:1::100"),
							textInput(row, "prefixes", "fd00:1234:abcd:100::/64", null, check(row, "prefixes"))
						);

					cells.push(checkbox(row, "enabled"));

					return cells;
				}
			});
		},

		renderSubnet: function(tab) {
			var self = this;
			var nodes;

			if (tab.removed) {
				this.editorNode.replaceChildren(E("div", { "class": "cbi-section" }, [
					E("h3", {}, [ tab.label ]),
					notice("warning", [
						E("p", _("This subnet will be removed from the Kea configuration when you save.")),
						E("button", {
							"class": "btn cbi-button",
							"click": function(ev) {
								ev.preventDefault();
								tab.removed = false;
								self.renderTabBar();
								self.renderTab();
							}
						}, _("Keep the subnet"))
					])
				]));
				return;
			}

			nodes = [
				E("div", { "class": "cbi-section" }, [ E("h3", {}, [ tab.label ]) ].concat(
					this.renderFields(tab),
					tab.source ? [ field("", E("button", {
						"class": "btn cbi-button cbi-button-remove",
						"click": function(ev) {
							ev.preventDefault();
							dialogs.confirm(_("Remove subnet"),
								_("Remove this subnet with all its pools, options and reservations from the Kea configuration? Nothing is written until you save."),
								_("Remove subnet"),
								function() {
									tab.removed = true;
									self.renderTabBar();
									self.renderTab();
								});
						}
					}, _("Remove subnet"))) ] : []
				)),
				this.renderPools(tab)
			];

			if (!isV4)
				nodes.push(this.renderPdPools(tab));

			nodes.push(
				this.renderOptions(tab.options,
					_("DHCP options of this subnet that have no field above. Use the option name or its numeric code.")),
				this.renderReservations(tab)
			);

			this.editorNode.replaceChildren.apply(this.editorNode, nodes);
		},

		/* ---- the global settings tab ---- */

		renderGlobal: function() {
			var global = this.global;
			var check = function(name) {
				return function() {
					return model.fieldError(familyName, global, name);
				};
			};
			var input = function(name, placeholder) {
				return field(model.label(name), textInput(global, name, placeholder, "number", check(name)));
			};
			var nodes = [
				E("h3", _("Global settings")),
				E("div", { "class": "cbi-section-descr" },
					_("Values for every subnet that does not set its own.")),
				input("renewTimer", "900"),
				input("rebindTimer", "1800")
			];

			if (!isV4)
				nodes.push(input("preferredLifetime", "3000"));

			nodes.push(
				input("validLifetime", "3600"),
				field(model.label("lfcInterval"),
					textInput(global, "lfcInterval", "3600", "number", check("lfcInterval")),
					_("How often, in seconds, the lease file is compacted; 0 turns it off. Needs the kea-lfc package.") +
						(global.leaseType && global.leaseType !== "memfile" ?
							" " + _("The lease database is not a memfile, so this setting has no effect.") : "")),
				field(model.label("logOutput"),
					select(global, "logOutput", logOutputChoices(global)),
					_("Where the loggers of this daemon write. The Overview page shows what reaches the system log. Kea keeps log files in /var/log/kea, a directory OpenWrt does not have unless something creates it after every boot; without it nothing is logged.")),
				input("socketRetries", "60"),
				field(model.label("socketRetryWait"),
					textInput(global, "socketRetryWait", "2000", "number", check("socketRetryWait")),
					_("How often Kea tries again to open its sockets on an interface that is not ready, and how long it waits in between, in milliseconds. Without retries, a Kea that is started at boot before its interface is up keeps running and never listens. When this page makes Kea listen on an interface and neither value is set, it sets 60 and 2000."))
			);

			var dns = this.renderDnsNames(global);

			if (dns)
				nodes.push(dns);

			this.editorNode.replaceChildren(
				E("div", { "class": "cbi-section" }, nodes),
				this.renderOptions(global.options,
					_("DHCP options sent to the clients of every subnet. Use the option name or its numeric code."))
			);
		},

		/*
		 * The switch for client names in the local DNS. Shown when the
		 * packages it needs are installed, and also when the file has the
		 * entry without them, so that it can be switched off.
		 */
		renderDnsNames: function(global) {
			var hooks = this.status.hooks || {};
			var installed = !!(hooks.run_script && hooks.dns_hosts);
			var current = global.dnsNamesState;

			if (current.state === "other")
				return field(model.label("dnsNames"),
					E("em", {}, _("not available")),
					_("The run_script hook of Kea already runs another script, %s. This page leaves that entry alone.").format(current.script || "?"));

			if (!installed && current.state === "off")
				return null;

			/* Without an answer nobody knows what is installed. */
			return field(model.label("dnsNames"), checkbox(global, "dnsNames"), installed || !this.status.hooks ?
				_("Kea tells the kea-dnsmasq-hosts package about every lease, and dnsmasq then answers for the names of the clients in the local DNS. Kea loads the hook when it is restarted, which Save & Apply does.") :
				_("Kea does not start with this setting: the hook library of kea-hook-run-script or the script of kea-dnsmasq-hosts is not installed. Switch it off, or install both packages."));
		},

		renderHa: function() {
			var self = this;
			/* Without an answer nobody says that a package is not installed. */
			var nodes = hatab.render(familyName, this.ha, this.status.hooks || { ha: true, lease_cmds: true }, function() {
				self.renderHa();
			}, this.cluster);

			this.editorNode.replaceChildren.apply(this.editorNode, nodes);
		},

		renderTab: function() {
			if (this.parseError)
				this.editorNode.replaceChildren();
			else if (this.active === GLOBAL)
				this.renderGlobal();
			else if (this.active === HA)
				this.renderHa();
			else if (this.tabs[this.active])
				this.renderSubnet(this.tabs[this.active]);
			else
				this.editorNode.replaceChildren();
		},

		/* ---- saving ---- */

		/* Merge the form into the configuration; null if the form has errors. */
		buildConfig: function() {
			var hooks = this.status.hooks || {};

			if (this.global && hooks.dir)
				this.global.hooksDir = hooks.dir;

			var result = model.applyTabs(familyName, this.config, this.tabs, this.global);
			var withHa = haModel.apply(familyName, result.config || this.config, this.ha, hooks.dir);
			var errors = (result.errors || []).concat(withHa.errors || []);

			if (errors.length) {
				ui.addNotification(null, E("pre", {
					"style": "white-space: pre-wrap"
				}, [ errors.join("\n") ]), "danger");
				return null;
			}

			return withHa.config;
		},

		showChanges: function() {
			var config = this.buildConfig();

			if (config)
				dialogs.showChanges(
					model.lineDiff(model.serialize(this.config), model.serialize(config)),
					this.hasComments ?
						_("Compared without the comments of the file, which a save removes.") : null);
		},

		write: function(config, apply) {
			var self = this;

			return backend.write(familyName, model.serialize(config), apply, this.revision).then(function(saved) {
				/* Kea refused the file: the form keeps what was typed. */
				if (saved)
					return self.reload();
			});
		},

		save: function(apply) {
			return backend.saveOnce(this, apply, this.saveNow.bind(this, apply));
		},

		saveNow: function(apply) {
			var config;

			/* The form is not there. What was saved before may wait all the same. */
			if (this.parseError) {
				if (apply)
					return backend.applyWaiting();

				backend.notify(_("There are no changes to save."));
				return Promise.resolve();
			}

			config = this.buildConfig();

			if (!config)
				return Promise.resolve();

			/* What was undone here may be in the file, when the save of it got no answer. */
			if (model.deepEqual(config, this.config) && !backend.isUnsure(familyName, this.revision)) {
				/* What was saved before may still wait to be applied. */
				if (apply)
					return backend.applyWaiting();

				backend.notify(_("There are no changes to save."));
				return Promise.resolve();
			}

			return this.write(config, apply);
		},

		removeSamples: function() {
			var self = this;

			dialogs.confirm(_("Remove example entries"),
				_("Remove the example subnet, example global options and example client class shipped with Kea, and save the configuration together with your current changes?"),
				_("Remove and save"),
				function() {
					return backend.saveOnce(self, false, function() {
						var config = self.buildConfig();

						return config ? self.write(model.removeSamples(familyName, config), false) : null;
					});
				});
		},

		handleSave: function(ev) {
			return this.save(false);
		},

		handleSaveApply: function(ev, mode) {
			return this.save(true);
		},

		handleReset: function(ev) {
			return this.reload();
		},

		render: function(data) {
			/* null without an answer */
			this.interfaces = data[1];
			this.told = !!data[2];
			this.status = data[2] || {};
			/* The nodes of a cluster to fill the high availability tab from, if any. */
			this.cluster = haModel.clusterNodes(data[3]);
			this.active = 0;
			this.pairNode = E("div", {});
			this.noticesNode = E("div", {});
			this.tabBarNode = E("div", {});
			this.editorNode = E("div", {});

			this.setConfig(data[0] || {});
			this.redraw();
			pairbox.mount(this.pairNode);

			return E("div", {}, [
				E("h2", [ page.title ]),
				this.pairNode,
				this.noticesNode,
				this.tabBarNode,
				this.editorNode
			]);
		}
	});
}

return baseclass.extend({
	createView: createView
});
