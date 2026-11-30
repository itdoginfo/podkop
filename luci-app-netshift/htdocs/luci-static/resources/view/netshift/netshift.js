"use strict";
"require view";
"require form";
"require baseclass";
"require network";
"require uci";
"require ui";
"require view.netshift.main as main";

// Settings content
"require view.netshift.settings as settings";

// Sections content
"require view.netshift.section as section";

// Dashboard content
"require view.netshift.dashboard as dashboard";

// Local devices content
"require view.netshift.devices as devices";

// Connections content
"require view.netshift.connections as connections";

// Diagnostic content
"require view.netshift.diagnostic as diagnostic";

// Component Manager content
"require view.netshift.manager as manager";

const EntryPoint = {
  async handleSaveApply(ev, mode) {
    await this.handleSave(ev);
    const pending = (await uci.changes()).netshift ?? [];
    if (!pending.length) {
      return ui.changes.apply(mode == "0");
    }

    const changes = new Map();
    for (const [operation, sectionId, field, value] of pending) {
      const change = changes.get(sectionId) ?? {
        added: false,
        removed: false,
        reordered: false,
        fields: new Set(),
      };
      if (operation === "add") {
        change.added = true;
      } else if (operation === "remove" && field == null) {
        change.removed = true;
      } else if (operation === "order") {
        change.reordered = true;
      } else if (field != null && (operation === "remove" || value != null)) {
        change.fields.add(field);
      }
      changes.set(sectionId, change);
    }

    const rows = Array.from(changes, ([sectionId, change]) => {
      const labels = [];
      if (change.added) labels.push(_("Section added"));
      if (change.removed) labels.push(_("Section removed"));
      if (change.reordered) labels.push(_("Section order changed"));
      labels.push(...Array.from(change.fields).sort());
      return E("li", {}, [
        E("strong", {}, [sectionId]),
        labels.length ? " · " + labels.join(", ") : "",
      ]);
    });

    ui.showModal(_("Preview NetShift changes"), [
      E("p", {}, [
        _(
          "These changes are saved and waiting to be applied. The running service still uses the previous settings.",
        ),
      ]),
      E("ul", {}, rows),
      E("div", { class: "right" }, [
        E("button", { class: "btn", click: () => ui.hideModal() }, [_("Back")]),
        " ",
        E(
          "button",
          {
            class: "btn cbi-button cbi-button-apply",
            click: () => {
              ui.hideModal();
              return ui.changes.apply(mode == "0");
            },
          },
          [_("Apply changes")],
        ),
      ]),
    ]);
  },

  async render() {
    main.injectGlobalStyles();
    // what the installed core can do, for the validators and the hints
    await main.loadCoreCapabilities();

    const netshiftMap = new form.Map(
      "netshift",
      _("NetShift Settings"),
      _("Configuration for NetShift service"),
    );
    // Enable tab views
    netshiftMap.tabbed = true;

    // Dashboard tab (first / landing tab)
    const dashboardSection = netshiftMap.section(
      form.TypedSection,
      "dashboard",
      _("Dashboard"),
    );
    dashboardSection.anonymous = true;
    dashboardSection.addremove = false;
    dashboardSection.cfgsections = function () {
      return ["dashboard"];
    };

    // Render dashboard content
    dashboard.createDashboardContent(dashboardSection);

    // Sections tab
    const sectionsSection = netshiftMap.section(
      form.TypedSection,
      "section",
      _("Sections"),
    );
    sectionsSection.anonymous = false;
    sectionsSection.addremove = true;
    sectionsSection.template = "cbi/simpleform";

    // Render section content
    section.createSectionContent(sectionsSection);

    // Settings tab
    const settingsSection = netshiftMap.section(
      form.TypedSection,
      "settings",
      _("Settings"),
    );
    settingsSection.anonymous = true;
    settingsSection.addremove = false;
    // Make it named [ config settings 'settings' ]
    settingsSection.cfgsections = function () {
      return ["settings"];
    };

    // Render settings content
    settings.createSettingsContent(settingsSection);

    // Devices tab: drives the Fully Routed IPs / Routing Excluded IPs widgets
    const devicesSection = netshiftMap.section(
      form.TypedSection,
      "devices",
      _("Devices"),
    );
    devicesSection.anonymous = true;
    devicesSection.addremove = false;
    devicesSection.cfgsections = function () {
      return ["devices"];
    };

    devices.createDevicesContent(
      devicesSection,
      sectionsSection,
      settingsSection,
    );

    // Connections tab: the live connection table
    const connectionsSection = netshiftMap.section(
      form.TypedSection,
      "connections",
      _("Connections"),
    );
    connectionsSection.anonymous = true;
    connectionsSection.addremove = false;
    connectionsSection.cfgsections = function () {
      return ["connections"];
    };

    connections.createConnectionsContent(connectionsSection);

    // Component Manager tab
    const managerSection = netshiftMap.section(
      form.TypedSection,
      "manager",
      _("Component Manager"),
    );
    managerSection.anonymous = true;
    managerSection.addremove = false;
    managerSection.cfgsections = function () {
      return ["manager"];
    };

    // Render Component Manager content
    manager.createManagerContent(managerSection);

    // Diagnostics can issue network requests from the router.
    if (L.hasViewPermission()) {
      // Diagnostic tab
      const diagnosticSection = netshiftMap.section(
        form.TypedSection,
        "diagnostic",
        _("Diagnostics"),
      );
      diagnosticSection.anonymous = true;
      diagnosticSection.addremove = false;
      diagnosticSection.cfgsections = function () {
        return ["diagnostic"];
      };

      // Render diagnostic content
      diagnostic.createDiagnosticContent(diagnosticSection);
    }

    // Inject core service
    main.coreService();

    return netshiftMap.render();
  },
};

return view.extend(EntryPoint);
