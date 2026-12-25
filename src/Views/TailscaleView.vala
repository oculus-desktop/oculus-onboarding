/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/*
 * Oculus Desktop: opt in to Tailscale. Turning the switch on starts the Tailscale service (an administrator
 * authenticates through pkexec), then signs in: the sign-in page opens in the browser and this page waits until the
 * device has joined the tailnet. Everything else (exit nodes, MagicDNS, sending files) lives in Settings → Network.
 */
public class Onboarding.TailscaleView : AbstractOnboardingView {
    private const string HELPER = "/usr/libexec/oculus-tailscale";
    // Set by the tests to run a stand-in
    public static string? helper_override;

    private Gtk.Switch toggle;
    private Gtk.Spinner spinner;
    private Gtk.Label status_label;
    private Gtk.Label error_label;
    private Gtk.Button login_button;
    private Gtk.Entry server_entry;
    private DBusProxy? service = null;
    private bool syncing = true;
    private bool signing_in = false;
    private string opened_url = "";

    public static bool available () {
        return FileUtils.test (helper_override ?? HELPER, FileTest.IS_EXECUTABLE)
            && Environment.find_program_in_path ("tailscale") != null;
    }

    public TailscaleView () {
        Object (
            view_name: "tailscale",
            description: _("Connect your devices over a private network. Share files between them, reach them by name from anywhere, and use another device as an exit node. You can change this later in System Settings."),
            icon_name: "com.oculusdesktop.tailscale",
            title: _("Use Tailscale")
        );
    }

    construct {
        var image = new Gtk.Image.from_icon_name ("com.oculusdesktop.tailscale") {
            icon_size = Gtk.IconSize.LARGE
        };

        toggle = new Gtk.Switch () {
            valign = CENTER
        };
        toggle.update_property_value ({ LABEL }, { _("Tailscale") });

        spinner = new Gtk.Spinner () {
            valign = CENTER,
            visible = false
        };

        var label = new Granite.HeaderLabel (_("Tailscale")) {
            hexpand = true,
            mnemonic_widget = toggle,
            secondary_text = _("Start Tailscale and sign in to your tailnet.")
        };

        var row = new Granite.Box (Gtk.Orientation.HORIZONTAL, Granite.Box.Spacing.HALF);
        row.append (image);
        row.append (label);
        row.append (spinner);
        row.append (toggle);

        status_label = new Gtk.Label ("") {
            wrap = true,
            xalign = 0,
            visible = false
        };
        status_label.add_css_class (Granite.CssClass.DIM);

        login_button = new Gtk.Button.with_label (_("Open Sign-In Page")) {
            halign = START,
            visible = false
        };
        login_button.clicked.connect (() => open_url (true));

        error_label = new Gtk.Label ("") {
            wrap = true,
            xalign = 0,
            visible = false
        };
        error_label.add_css_class (Granite.CssClass.ERROR);

        server_entry = new Gtk.Entry () {
            placeholder_text = "https://headscale.example.com"
        };
        var server_label = new Granite.HeaderLabel (_("Headscale Server")) {
            mnemonic_widget = server_entry,
            secondary_text = _("Leave empty to use Tailscale's service.")
        };
        var server_box = new Gtk.Box (VERTICAL, 6);
        server_box.append (server_label);
        server_box.append (server_entry);

        var server_expander = new Gtk.Expander (_("Use another server")) {
            child = server_box
        };

        custom_bin.append (row);
        custom_bin.append (server_expander);
        custom_bin.append (status_label);
        custom_bin.append (login_button);
        custom_bin.append (error_label);

        toggle.notify["active"].connect (() => {
            if (!syncing) {
                apply.begin (toggle.active);
            }
        });

        connect_service.begin ();
    }

    private async void connect_service () {
        try {
            service = yield DBusProxy.create_for_bus (
                BusType.SESSION, DBusProxyFlags.NONE, null,
                "com.oculusdesktop.tailscale", "/com/oculusdesktop/Tailscale1", "com.oculusdesktop.Tailscale1"
            );
            service.g_properties_changed.connect (() => update ());
        } catch (Error e) {
            warning ("Could not reach the Tailscale service: %s", e.message);
        }

        syncing = true;
        var state = state_name ();
        toggle.active = state != "Disabled" && state != "Unavailable";
        syncing = false;
        update ();
    }

    private string state_name () {
        if (service == null) {
            return "Unavailable";
        }
        var value = service.get_cached_property ("State");
        return value != null ? value.get_string () : "Unavailable";
    }

    private void update () {
        var state = state_name ();

        if (state == "Running") {
            signing_in = false;
            spinner.spinning = false;
            spinner.visible = false;
            login_button.visible = false;
            status_label.label = _("Connected to your tailnet.");
            status_label.visible = true;
        } else if (signing_in && (state == "NeedsLogin" || state == "NeedsMachineAuth")) {
            status_label.label = state == "NeedsMachineAuth"
                ? _("Waiting for an administrator to approve this device.")
                : _("Waiting for you to sign in in your browser…");
            status_label.visible = true;
            login_button.visible = state == "NeedsLogin";
            open_url (false);
        }
    }

    private void open_url (bool force) {
        var value = service != null ? service.get_cached_property ("AuthURL") : null;
        var url = value != null ? value.get_string () : "";
        if (url == "" || (!force && url == opened_url)) {
            return;
        }

        opened_url = url;
        try {
            AppInfo.launch_default_for_uri (url, null);
        } catch (Error e) {
            warning ("Could not open the sign-in page: %s", e.message);
        }
    }

    private void show_error (string message) {
        error_label.label = message;
        error_label.visible = true;
    }

    private async void apply (bool on) {
        error_label.visible = false;
        toggle.sensitive = false;
        spinner.visible = true;
        spinner.spinning = true;

        var ok = yield run_helper (on ? "enable" : "disable");

        var server = server_entry.text.strip ();
        if (ok && on && server != "") {
            ok = yield run_helper ("set-server", server);
        }

        if (ok && on && service != null) {
            signing_in = true;
            opened_url = "";
            status_label.label = _("Starting sign-in…");
            status_label.visible = true;
            try {
                yield service.call ("Up", null, DBusCallFlags.NONE, -1);
            } catch (Error e) {
                ok = false;
                show_error (_("Couldn't start sign-in: %s").printf (e.message));
            }
        }

        if (!ok) {
            // Put the switch back to what the system really has
            signing_in = false;
            syncing = true;
            toggle.active = !on;
            syncing = false;
            status_label.visible = false;
            login_button.visible = false;
        }

        if (!on || !ok) {
            spinner.spinning = false;
            spinner.visible = false;
        }
        if (!on && ok) {
            status_label.visible = false;
            login_button.visible = false;
        }

        toggle.sensitive = true;
        update ();
    }

    private async bool run_helper (string verb, string? argument = null) {
        try {
            string[] command = { "pkexec", helper_override ?? HELPER, verb };
            if (argument != null) {
                command += argument;
            }
            var process = new Subprocess.newv (command, SubprocessFlags.STDERR_PIPE);
            string? stderr_text;
            yield process.communicate_utf8_async (null, null, null, out stderr_text);
            if (!process.get_successful ()) {
                // 126 and 127: the authentication prompt was dismissed
                var code = process.get_exit_status ();
                if (code != 126 && code != 127) {
                    warning ("oculus-tailscale %s failed: %s", verb, stderr_text ?? "");
                    show_error (_("Couldn't change Tailscale. Try again from System Settings → Network."));
                }
                return false;
            }
        } catch (Error e) {
            show_error (e.message);
            return false;
        }
        return true;
    }
}
