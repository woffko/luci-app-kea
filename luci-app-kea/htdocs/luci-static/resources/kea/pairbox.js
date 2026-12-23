"use strict";
"require baseclass";
"require poll";
"require kea.backend as backend";
"require kea.dialogs as dialogs";
"require kea.pair as pair";
"require kea.widgets as widgets";

/*
 * The state of a high availability pair on a page. On the Overview page it
 * is a section of its own; on the pages that change a configuration it is
 * a box that shows only when there is something to say.
 */

var BOX = { apart: "warning", ok: "success", wait: "notice", bad: "danger" };

/* Seconds between two looks. */
var INTERVAL = 5;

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
		var refresh = function() {
			return backend.getPair().then(function(state) {
				var said = pair.describe(state);
				var text = JSON.stringify(said);

				/* Drawn again only when it changed, or a button would go away under the mouse. */
				if (text === shown)
					return;

				shown = text;
				node.replaceChildren.apply(node, self.render(state, said, always, function(action) {
					return backend.setPair(action).then(function() {
						shown = null;

						return refresh();
					});
				}));
			});
		};

		poll.add(refresh, INTERVAL);

		return refresh();
	},

	render: function(state, said, always, act) {
		var nodes = [];
		var buttons = [];

		if (said.kind === "none" || (said.kind === "ok" && !always && !said.replaced.length))
			return nodes;

		if (said.canStart)
			buttons.push(button("kea-pair-start", "action", _("Use the configuration of this node for both"), function() {
				dialogs.confirm(_("One configuration for the pair"), [
					_("The configuration of Kea on this node becomes the one of the pair. %s checks it, keeps a backup of its own files and takes it over; its Kea reads the new files while this node goes on serving. Only the name of the server and its own addresses stay different.").format(pair.partners(state))
				], _("Use it for both"), function() {
					return act("start");
				}, "positive");
			}));

		if (said.canRetry)
			buttons.push(button("kea-pair-retry", "action", _("Try again"), function() {
				return act("retry");
			}));

		if (said.kind !== "ok" || always)
			nodes.push(widgets.notice(BOX[said.kind] + " kea-pair kea-pair-" + said.kind,
				[ E("p", {}, E("strong", {}, [ said.title ])) ]
					.concat(paragraphs(said.lines))
					.concat(buttons.length ? [ E("p", {}, buttons) ] : [])));

		if (said.replaced.length)
			nodes.push(widgets.notice("warning kea-pair-replaced", paragraphs(said.replaced).concat([
				E("p", {}, button("kea-pair-seen", "neutral", _("Do not show this again"), function() {
					return act("seen");
				}))
			])));

		return nodes;
	}
});
