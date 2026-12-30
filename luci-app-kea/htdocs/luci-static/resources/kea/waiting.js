"use strict";
"require baseclass";
"require ui";
"require kea.backend as backend";
"require kea.changes as changes";
"require kea.dialogs as dialogs";
"require kea.model as model";

/*
 * The dialog behind the note at the top of the page: what is saved and not in
 * force, and what can be done about it. The words of its buttons are those of
 * LuCI's own dialog for unsaved changes.
 */

function describe(item) {
	var name = backend.daemonName(item.name);

	if (item.kind === "on")
		return E("p", {}, _("%s is switched on and does not run yet.").format(name));

	if (item.kind === "off")
		return E("p", {}, _("%s is switched off, and that is not applied yet.").format(name));

	return E("div", {}, [
		E("h5", {}, [ name + (item.path ? ": " + item.path : "") ]),
		item.unsure ? E("p", { "class": "alert-message warning kea-unsure" }, [
			!item.too_large && item.was === item.now ? _("The file is again as it was before it was changed.") + " " : "",
			_("Nobody can tell what Kea runs with: the file had been changed before and not applied, or Kea was given another configuration, or it does not answer now. More may change than is shown here.")
		]) : "",
		/* The router leaves the texts out when they are more than it can send. */
		item.too_large ? dialogs.renderChanges([ { op: "@", text: _("The texts are too large to compare line by line.") } ]) :
			item.was != null && (!item.unsure || item.was !== item.now) ? dialogs.renderChanges(model.lineDiff(item.was, item.now)) : ""
	]);
}

return baseclass.extend({
	open: function() {
		var self = this;

		return backend.getWaiting().then(function(found) {
			var items = found.items;
			/* Only who may change the files gets their texts, on whatever page this is. */
			var may = found.full;
			var sure = !items.some(function(item) {
				return item.unsure;
			});
			var button = function(kind, label, action) {
				return E("button", {
					"class": "btn cbi-button cbi-button-" + kind + " important",
					"click": ui.createHandlerFn(this, action)
				}, [ label ]);
			};

			/* A question came up meanwhile, such as one of Save & Apply. */
			if (dialogs.isAsking())
				return null;

			if (found.error)
				return backend.notify(found.error, "danger");

			if (!items.length) {
				ui.hideModal();

				return changes.refresh();
			}

			ui.showModal(_("Kea") + " / " + _("Unsaved Changes"), [
				E("p", {}, _("Saved, but not in force: Kea still runs with what it had before. It takes these changes when they are applied, and at the latest when the router starts again.")),
				E("div", { "class": "kea-waiting" }, items.map(describe)),
				E("div", { "class": "right" }, [
					E("button", { "class": "btn cbi-button", "click": ui.hideModal }, _("Close")), " ",
					may ? button("apply", _("Save & Apply"), function() {
						ui.hideModal();

						return backend.applyWaiting(items).then(function(done) {
							/* It is something else that waits now. */
							return done === null ? self.open() : done;
						});
					}) : "", " ",
					may && sure ? button("reset", _("Revert"), function() {
						ui.hideModal();

						return backend.revertWaiting(items);
					}) : ""
				])
			]);
		});
	}
});
