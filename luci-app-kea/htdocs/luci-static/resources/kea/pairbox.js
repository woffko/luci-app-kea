"use strict";
"require baseclass";
"require poll";
"require kea.backend as backend";
"require kea.changes as changes";
"require kea.dialogs as dialogs";
"require kea.pair as pair";
"require kea.widgets as widgets";

/*
 * The state of a high availability pair on a page. On the Overview page it
 * is a section of its own; on the pages that change a configuration it is
 * a box that shows only when there is something to say.
 */

var BOX = { apart: "warning", ok: "success", wait: "notice", bad: "danger" };

/*
 * Seconds between two looks, until one after a request, and until a button
 * can be used again when nothing came of it.
 */
var INTERVAL = 5;
var SOON = 3;
var AGAIN = 12;

function paragraphs(lines) {
	return lines.map(function(line) {
		return E("p", { "style": "margin: .25rem 0" }, [ line ]);
	});
}

function button(name, kind, label, action) {
	return E("button", {
		"class": "btn cbi-button cbi-button-" + kind + " " + name,
		"click": function(ev) {
			ev.preventDefault();

			return action();
		}
	}, [ label ]);
}

return baseclass.extend({
	/*
	 * Fill "node" with the state and keep it up to date. With "always" it
	 * is shown also when all is well.
	 */
	mount: function(node, always) {
		var self = this;
		var shown = null;
		var wait = function(seconds) {
			return new Promise(function(resolve) {
				window.setTimeout(resolve, seconds * 1000);
			});
		};
		var refresh = function() {
			changes.refresh();

			return backend.askPair().then(function(state) {
				var said = pair.describe(state);
				var text = JSON.stringify(said);

				/* Drawn again only when it changed, or a button would go away under the mouse. */
				if (text === shown)
					return;

				shown = text;
				node.replaceChildren.apply(node, self.render(state, said, always, function(action) {
					/* The service does it, a moment later. */
					node.querySelectorAll("button").forEach(function(button) {
						button.disabled = true;
					});

					return backend.setPair(action, state.lost).then(function(reply) {
						if (!reply.result) {
							backend.notify(reply.unanswered ? reply.error : pair.refusal(state, reply), "danger");
							shown = null;

							return refresh();
						}

						wait(AGAIN).then(function() {
							shown = null;

							return refresh();
						});

						return wait(SOON).then(refresh);
					});
				}));
			}, function() {
				/* Without an answer it stays as it was. */
			});
		};

		poll.add(refresh, INTERVAL);

		return refresh();
	},

	render: function(state, said, always, act) {
		var nodes = [];
		var buttons = [];
		var may = L.hasViewPermission() !== false;

		if (said.kind === "none" || (said.kind === "ok" && !always && !said.replaced.length))
			return nodes;

		if (may && said.canStart)
			buttons.push(button("kea-pair-start", "action", _("Use the configuration of this node for both"), function() {
				dialogs.confirm(_("One configuration for the pair"), [
					_("The configuration of Kea on this node becomes the one of the pair. %s checks it, keeps a backup of its own files and takes it over; its Kea reads the new files while this node goes on serving. Only the name of the server and its own addresses stay different.").format(pair.partners(state))
				], _("Use it for both"), function() {
					return act("start");
				}, "positive");
			}));

		if (may && said.canRetry)
			buttons.push(button("kea-pair-retry", "action", _("Try again"), function() {
				return act("retry");
			}));

		/* Where the pair was started. */
		if (may && said.canStop && always)
			buttons.push(button("kea-pair-stop", "neutral", _("End the pair…"), function() {
				dialogs.confirm(_("Separate configurations"), [
					_("Every node keeps the configuration of Kea it has now, and a change stays on the node it is made on. The nodes go on standing in for each other, so this is only for taking a node out, or for a change that must not reach %s yet.").format(pair.partners(state))
				], _("End the pair"), function() {
					return act("stop");
				});
			}));

		if (said.kind !== "ok" || always)
			nodes.push(widgets.notice(BOX[said.kind] + " kea-pair kea-pair-" + said.kind,
				[ E("p", {}, E("strong", {}, [ said.title ])) ]
					.concat(paragraphs(said.lines))
					.concat(buttons.length ? [ E("p", {}, buttons.reduce(function(row, item) {
						return row.concat(row.length ? [ " ", item ] : [ item ]);
					}, [])) ] : [])));

		if (said.replaced.length)
			nodes.push(widgets.notice("warning kea-pair-replaced", paragraphs(said.replaced).concat(may ? [
				E("p", {}, button("kea-pair-seen", "neutral", _("Do not show this again"), function() {
					return act("seen");
				}))
			] : [])));

		return nodes;
	}
});
