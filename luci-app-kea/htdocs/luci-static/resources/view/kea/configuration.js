"use strict";
"require rpc";
"require view";
"require ui";
"require kea.backend as backend";
"require kea.pairbox as pairbox";
"require kea.model as model";
"require kea.dialogs as dialogs";

var callConfigList = rpc.declare({
	object: "luci.kea",
	method: "getConfigList",
	expect: { configs: {} },
	reject: true
});

function configTitle(item) {
	return (item.title || item.name) + " (" + item.name + ")";
}

/* "20261111T184300Z_2" -> "2026-11-11 18:43:00 UTC (2)" */
function backupLabel(backup) {
	var match = String(backup.id).match(/^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z(?:_(\d+))?$/);
	var label = match ?
		match[1] + "-" + match[2] + "-" + match[3] + " " + match[4] + ":" + match[5] + ":" + match[6] + " UTC" +
			(match[7] ? " (" + match[7] + ")" : "") :
		String(backup.id);

	return label + ", " + backup.size + " " + _("bytes");
}

/*
 * The message of a JSON syntax error in the text, or null. Kea reads more
 * than JSON: a file that uses its include directive is left to Kea itself.
 */
function syntaxError(content) {
	if (/<\?\s*include\b/.test(content))
		return null;

	return model.parseConfig(content).error;
}

function renderValidation(config) {
	var valid = config.valid === true;

	return E("div", { "class": "cbi-section" }, [
		E("h3", _("Validation")),
		E("div", {
			"class": valid ? "alert-message success" : "alert-message warning"
		}, valid ? _("Valid") : _("Invalid")),
		valid ? (backend.renderWarnings(config.warnings) || "") : "",
		config.validation ? E("pre", {
			"style": "white-space: pre-wrap; max-height: 18rem; overflow: auto"
		}, [ config.validation ]) : ""
	]);
}

return view.extend({
	load: function() {
		return L.resolveDefault(callConfigList(), null);
	},

	loadConfig: function(name) {
		var self = this;
		var request = this.request = (this.request || 0) + 1;

		return Promise.all([
			backend.getConfig(name),
			backend.listBackups(name)
		]).then(function(data) {
			var config = data[0];

			/* A newer request was started while this one was in flight. */
			if (request !== self.request)
				return;

			if (!config || !config.result) {
				/* There is no file of before to go on showing: the reason stands in its place. */
				if (!self.currentName) {
					self.editorNode.replaceChildren(E("div", { "class": "alert-message warning kea-not-shown" },
						[ (config && config.error) || _("Failed to load Kea config.") ]));
					return;
				}

				backend.notifyFailure(config, _("Failed to load Kea config."));
				self.selector.value = self.currentName;

				return;
			}

			self.currentName = name;
			self.selector.value = name;
			self.currentConfig = config;
			self.backups = data[1];
			self.renderEditor();
		});
	},

	save: function(apply) {
		return backend.saveOnce(this, apply, this.saveNow.bind(this, apply));
	},

	saveNow: function(apply) {
		var self = this;
		var name = this.currentName;
		var config = this.currentConfig;
		var content = name && this.textarea.value;
		var error;

		/*
		 * Without a file in the editor there is none that was changed. What was undone in it
		 * may be in the file, when the save of it got no answer.
		 */
		if (!name || (content === config.content && !backend.isUnsure(name, config.revision))) {
			/* What was saved before may still wait to be applied. */
			if (apply)
				return backend.applyWaiting();

			backend.notify(_("There are no changes to save."));
			return Promise.resolve();
		}

		/* Catch a typo here, before the file goes to the router to be checked by Kea. */
		error = syntaxError(content);

		if (error) {
			ui.addNotification(null, E("p", {}, [ _("The text is not valid JSON, nothing was saved") + ": " + error ]), "danger");
			return Promise.resolve();
		}

		return backend.write(name, content, apply, config.revision).then(function(saved) {
			/* Kea refused the text: it stays in the editor to be corrected. */
			if (!saved)
				return;

			/* What the editor goes by when the file cannot be loaded again now. */
			config.content = content;
			config.revision = saved.revision;

			return self.loadConfig(name);
		});
	},

	restore: function(id) {
		var self = this;
		var name = this.currentName;

		dialogs.confirm(_("Restore backup"),
			_("Replace the current file with the selected backup? The current file is backed up first, and unsaved changes in the editor are discarded."),
			_("Restore"),
			function() {
				return backend.restoreBackup(name, id).then(function(restored) {
					if (restored)
						backend.tellSaved(name, true);

					return self.loadConfig(name);
				});
			});
	},

	renderBackups: function() {
		var self = this;
		var backups = this.backups;
		var select;

		if (!backups)
			return E("div", { "class": "cbi-section" }, [ E("h3", _("Backups")), backend.noAnswer() ]);

		if (!backups.length)
			return E("div", { "class": "cbi-section" }, [
				E("h3", _("Backups")),
				E("p", _("No backups yet. A backup is made each time this file is changed from LuCI."))
			]);

		select = E("select", {
			"class": "cbi-input-select",
			"style": "min-width: 24em"
		}, backups.map(function(backup) {
			return E("option", { "value": backup.id }, [ backupLabel(backup) ]);
		}));

		return E("div", { "class": "cbi-section" }, [
			E("h3", _("Backups")),
			E("div", { "class": "cbi-section-descr" },
				_("A backup is made each time this file is changed from LuCI. The newest ten are kept.")),
			E("div", { "class": "cbi-value" }, [
				E("label", { "class": "cbi-value-title" }, _("Backup")),
				E("div", { "class": "cbi-value-field" }, [
					select,
					" ",
					E("button", {
						"class": "btn cbi-button cbi-button-action",
						"click": function(ev) {
							ev.preventDefault();
							self.restore(select.value);
						}
					}, _("Restore"))
				])
			])
		]);
	},

	/* Tell the user about a JSON syntax error while they type. */
	renderSyntax: function() {
		var error = syntaxError(this.textarea.value);

		this.textarea.classList.toggle("cbi-input-invalid", !!error);
		this.syntaxNode.replaceChildren(error ?
			E("div", { "class": "alert-message warning" }, [ _("JSON syntax error") + ": " + error ]) : "");
	},

	renderEditor: function() {
		var self = this;
		var config = this.currentConfig || {};

		this.syntaxNode = E("div", { "class": "kea-syntax" });
		this.textarea = E("textarea", {
			"style": "width: 100%; min-height: 34rem; font-family: monospace",
			"spellcheck": "false",
			"input": function() {
				self.renderSyntax();
			}
		});

		/* As text: a child would be read as HTML and "&amp;" become "&". */
		this.textarea.value = config.content || "";

		this.editorNode.replaceChildren(
			E("div", { "class": "cbi-section" }, [
				E("h3", [ config.path || this.currentName ]),
				config.withheld ? E("div", { "class": "alert-message warning kea-withheld" },
					_("There is a secret in this file, and nobody can tell where it begins and ends: the file has an error, or it includes a piece of another file. Only a user who may change the file gets to see it.")) : "",
				this.textarea,
				this.syntaxNode,
				E("div", { "class": "right", "style": "margin-top: .5rem" }, E("button", {
					"class": "btn cbi-button",
					"click": function(ev) {
						ev.preventDefault();
						dialogs.showChanges(model.lineDiff(self.currentConfig.content, self.textarea.value));
					}
				}, _("Show changes")))
			]),
			renderValidation(config),
			this.renderBackups()
		);
	},

	handleSave: function(ev) {
		return this.save(false);
	},

	handleSaveApply: function(ev, mode) {
		return this.save(true);
	},

	handleReset: function(ev) {
		return this.currentName ? this.loadConfig(this.currentName) : Promise.resolve();
	},

	render: function(configs) {
		var self = this;
		var items = (configs || {}).items || [];
		/* Not every daemon needs to be installed. */
		var first = items.filter(function(item) {
			return item.exists;
		})[0] || items[0];
		var selector = this.selector = E("select", {
			"class": "cbi-input-select",
			"change": function(ev) {
				return self.loadConfig(ev.target.value);
			}
		}, items.map(function(item) {
			return E("option", { "value": item.name }, configTitle(item));
		}));

		this.editorNode = E("div", {}, items.length ?
			E("div", { "class": "spinning" }, _("Loading...")) :
			configs ? E("div", { "class": "cbi-section" }, _("No Kea config files were found.")) : backend.noAnswer());

		if (first) {
			selector.value = first.name;
			this.loadConfig(first.name);
		}

		this.pairNode = E("div", {});
		pairbox.mount(this.pairNode);

		return E("div", {}, [
			E("h2", _("Kea Configuration")),
			this.pairNode,
			E("div", { "class": "cbi-section" }, [
				E("div", { "class": "cbi-value" }, [
					E("label", { "class": "cbi-value-title" }, _("Config")),
					E("div", { "class": "cbi-value-field" }, selector)
				])
			]),
			this.editorNode
		]);
	}
});
