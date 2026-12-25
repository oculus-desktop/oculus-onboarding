/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/*
 * Oculus Desktop: Oculus Apps is the only Flatpak remote that ships enabled. This page lets the user opt in to the
 * optional sources (definitions in /usr/share/oculus/remotes/) and to the Extra Codecs app, which installs the
 * patent-encumbered codecs from RPM Fusion. Each switch applies immediately, system-wide, through the flatpak command
 * (polkit asks for an administrator's password), and shows the real state of the system when the page opens.
 */
public class Onboarding.SoftwareSourcesView : AbstractOnboardingView {
    private const string REMOTES_DIR = "/usr/share/oculus/remotes";
    // Set by the tests to use definitions of their own
    public static string? remotes_override;
    private const string OCULUS_REMOTE = "oculus";
    private const string CODECS_APP = "com.oculusdesktop.ExtraCodecs";
    private const string FILTER_PATH = "/usr/share/oculus/filters/in-image-apps.filter";

    private Gee.ArrayList<SourceRow> rows;
    private Gtk.Label warning_label;
    private Gtk.Label error_label;
    private bool syncing = true;

    public static bool available () {
        return Environment.find_program_in_path ("flatpak") != null
            && FileUtils.test (Path.build_filename (remotes_override ?? REMOTES_DIR, "flathub.flatpakrepo"), FileTest.EXISTS);
    }

    public SoftwareSourcesView () {
        Object (
            view_name: "software-sources",
            description: _("Oculus Apps is always on. Add more app sources or codecs now, or change them later in Software."),
            icon_name: "system-software-install",
            title: _("Get More Software")
        );
    }

    construct {
        rows = new Gee.ArrayList<SourceRow> ();

        var codecs_row = new SourceRow (
            "codecs",
            "oculus-source-codecs",
            _("Extra Codecs"),
            _("Play H.264 and H.265 video in every app. Downloaded from RPM Fusion to this device.")
        );

        var codecs_notice = new Gtk.Label (
            _("These formats are covered by patents in some countries. Turn this on only if that is allowed where you live.")
        ) {
            wrap = true,
            xalign = 0
        };
        codecs_notice.add_css_class (Granite.CssClass.DIM);
        codecs_notice.add_css_class (Granite.CssClass.SMALL);

        custom_bin.append (codecs_row);
        custom_bin.append (codecs_notice);
        rows.add (codecs_row);

        add_remote_row ("fedora", "oculus-source-fedora", _("Fedora Flatpaks"), _("Apps built and signed by the Fedora Project."));
        add_remote_row ("flathub", "oculus-source-flathub", _("Flathub"), _("The largest app catalog. Apps are published by their developers, and some are proprietary."));
        add_remote_row ("flatpark", "oculus-source-flatpark", _("FlatPark"), _("Community catalog of vendor apps such as Chrome and Visual Studio Code, downloaded from the vendor's servers."));

        warning_label = new Gtk.Label (
            _("Apps from Flathub and FlatPark aren't reviewed or supported by %s. Many are proprietary, and most FlatPark apps are listed without their developer's approval. Software shows where each app comes from.").printf (Utils.os_name)
        ) {
            wrap = true,
            xalign = 0,
            visible = false
        };
        warning_label.add_css_class (Granite.CssClass.DIM);
        warning_label.add_css_class (Granite.CssClass.SMALL);

        error_label = new Gtk.Label ("") {
            wrap = true,
            xalign = 0,
            visible = false
        };
        error_label.add_css_class (Granite.CssClass.ERROR);

        custom_bin.append (warning_label);
        custom_bin.append (error_label);

        foreach (var row in rows) {
            row.toggle.notify["active"].connect (() => {
                if (!syncing) {
                    apply.begin (row, row.toggle.active);
                }
            });
        }

        sync_state.begin ();
    }

    private void add_remote_row (string id, string icon, string title, string subtitle) {
        // A source only appears when the image ships its definition
        if (!FileUtils.test (definition (id), FileTest.EXISTS)) {
            return;
        }

        var row = new SourceRow (id, icon, title, subtitle);
        custom_bin.append (row);
        rows.add (row);
    }

    private static int priority (string id) {
        switch (id) {
            case "fedora":
                return 0;
            case "flatpark":
                return -2;
            default:
                return -1;
        }
    }

    private static string definition (string id) {
        return Path.build_filename (remotes_override ?? REMOTES_DIR, id + ".flatpakrepo");
    }

    // Reflect what is really configured, so coming back to this page (or a previous choice made in Software) shows the truth
    private async void sync_state () {
        string remotes;
        yield run_flatpak ({ "remotes", "--system", "--columns=name,options" }, out remotes);

        var enabled = new Gee.HashSet<string> ();
        foreach (var line in remotes.split ("\n")) {
            var parts = line.split ("\t");
            if (parts.length > 0 && !(parts.length > 1 && "disabled" in parts[1])) {
                enabled.add (parts[0].strip ());
            }
        }

        string unused;
        var codecs_installed = (yield run_flatpak ({ "info", "--system", CODECS_APP }, out unused)) == null;

        foreach (var row in rows) {
            row.toggle.active = row.id == "codecs" ? codecs_installed : row.id in enabled;
        }

        syncing = false;
        update_warning ();
    }

    private async void apply (SourceRow row, bool on) {
        row.busy = true;
        error_label.visible = false;

        // One flatpak invocation per entry, arguments separated by newlines (Vala has no list of arrays)
        var steps = new Gee.ArrayList<string> ();
        if (row.id == "codecs") {
            if (on) {
                steps.add (string.joinv ("\n", { "install", "--system", "--noninteractive", "-y", OCULUS_REMOTE, CODECS_APP }));
            } else {
                steps.add (string.joinv ("\n", { "uninstall", "--system", "--noninteractive", "-y", CODECS_APP }));
            }
        } else if (on) {
            // Same rules as System Settings → Applications → Software Sources: Fedora, Flathub and FlatPark (filtered) hide
            // the apps the image ships as RPMs, and when an app is in several sources Oculus wins, then Fedora, Flathub, FlatPark
            string[] options = { "--system", "--prio=%d".printf (priority (row.id)) };
            if (FileUtils.test (FILTER_PATH, FileTest.EXISTS)) {
                options += "--filter=%s".printf (FILTER_PATH);
            }

            var add_args = new string[] { "remote-add", "--if-not-exists" };
            foreach (var option in options) {
                add_args += option;
            }
            add_args += row.id;
            add_args += definition (row.id);
            steps.add (string.joinv ("\n", add_args));

            var modify_args = new string[] { "remote-modify", "--enable" };
            foreach (var option in options) {
                modify_args += option;
            }
            modify_args += row.id;
            steps.add (string.joinv ("\n", modify_args));
        } else {
            steps.add (string.joinv ("\n", { "remote-delete", "--system", row.id }));
        }

        string? failure = null;
        foreach (var step in steps) {
            string unused;
            failure = yield run_flatpak (step.split ("\n"), out unused);
            if (failure != null) {
                break;
            }
        }

        if (failure != null) {
            warning ("Couldn't change %s: %s", row.id, failure);
            // flatpak's words when the password prompt is cancelled or refused; the network isn't the problem then
            if ("not allowed for user" in failure) {
                error_label.label = _("“%s” wasn't changed: that needs an administrator's password.").printf (row.title);
            } else {
                error_label.label = _("Couldn't change “%s”. Check your network connection and try again.").printf (row.title);
            }
            error_label.visible = true;

            // Put the switch back to what the system really has
            syncing = true;
            row.toggle.active = !on;
            syncing = false;
        }

        row.busy = false;
        update_warning ();
    }

    private void update_warning () {
        var shown = false;
        foreach (var row in rows) {
            if ((row.id == "flathub" || row.id == "flatpark") && row.toggle.active) {
                shown = true;
            }
        }
        warning_label.visible = shown;
    }

    // Runs flatpak, returns null on success or the error text
    private async string? run_flatpak (string[] args, out string output) {
        string[] argv = { "flatpak" };
        foreach (var arg in args) {
            argv += arg;
        }

        output = "";
        try {
            var process = new Subprocess.newv (argv, SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_PIPE);
            string stdout_text;
            string stderr_text;
            yield process.communicate_utf8_async (null, null, out stdout_text, out stderr_text);
            output = stdout_text ?? "";

            if (!process.get_successful ()) {
                return (stderr_text ?? "").strip ();
            }
        } catch (Error e) {
            return e.message;
        }

        return null;
    }

    private class SourceRow : Granite.Box {
        public string id { get; construct; }
        public string icon { get; construct; }
        public string title { get; construct; }
        public string subtitle { get; construct; }
        public Gtk.Switch toggle { get; private set; }
        public bool busy {
            set {
                spinner.spinning = value;
                spinner.visible = value;
                toggle.sensitive = !value;
            }
        }

        private Gtk.Spinner spinner;

        public SourceRow (string id, string icon, string title, string subtitle) {
            Object (
                id: id,
                icon: icon,
                title: title,
                subtitle: subtitle,
                orientation: Gtk.Orientation.HORIZONTAL
            );
        }

        construct {
            var image = new Gtk.Image.from_icon_name (icon) {
                icon_size = Gtk.IconSize.LARGE
            };

            toggle = new Gtk.Switch () {
                valign = CENTER
            };
            toggle.update_property_value ({ LABEL }, { title });

            spinner = new Gtk.Spinner () {
                valign = CENTER,
                visible = false
            };

            var label = new Granite.HeaderLabel (title) {
                hexpand = true,
                mnemonic_widget = toggle,
                secondary_text = subtitle
            };

            child_spacing = HALF;
            append (image);
            append (label);
            append (spinner);
            append (toggle);
        }
    }
}
