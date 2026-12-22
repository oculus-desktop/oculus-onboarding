/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/*
 * Oculus Desktop: offer dictation (Myna). Turning the switch on downloads the speech models and starts the Myna user
 * services, the same steps as System Settings → Keyboard → Dictation. Speech is recognised on this computer.
 * Offered once to every account, including ones that finished onboarding before dictation existed.
 */
public class Onboarding.DictationView : AbstractOnboardingView {
    private const string SCHEMA = "com.canonical.Myna.Dictation";
    private const string[] UNITS = { "myna.service", "myna-server.service" };

    private Gtk.Switch toggle;
    private Gtk.Label status_label;
    private Gtk.ProgressBar progress;
    private bool syncing = false;
    private bool busy = false;
    private int metered_megabytes = 0;

    public static bool available () {
        var source = GLib.SettingsSchemaSource.get_default ();
        if (source == null || source.lookup (SCHEMA, true) == null
            || Environment.find_program_in_path ("oculus-myna-models") == null) {
            return false;
        }

        // Already turned on (in Settings, say): nothing to offer
        try {
            string? output;
            Process.spawn_sync (null, { "systemctl", "--user", "is-enabled", UNITS[0] }, null,
                SpawnFlags.SEARCH_PATH | SpawnFlags.STDERR_TO_DEV_NULL, null, out output);
            return output == null || output.strip () != "enabled";
        } catch (Error e) {
            return true;
        }
    }

    public DictationView () {
        Object (
            view_name: "dictation",
            description: _("Speak instead of typing, in any app. What you say is turned into text on this computer and never leaves it. You can change this later in System Settings."),
            icon_name: "audio-input-microphone",
            title: _("Use Dictation")
        );
    }

    // Shown on its own, to an account that finished setting up earlier
    public void show_alone () {
        back_button.label = _("Not Now");
        back_button.action_name = "win.next";
        next_button.label = _("Done");
    }

    construct {
        toggle = new Gtk.Switch () {
            valign = CENTER
        };
        toggle.update_property_value ({ LABEL }, { _("Dictation") });

        var label = new Granite.HeaderLabel (_("Dictation")) {
            hexpand = true,
            mnemonic_widget = toggle,
            secondary_text = _("Press Super + V to start, and again to stop. Downloads the speech models once.")
        };

        var row = new Granite.Box (Gtk.Orientation.HORIZONTAL, Granite.Box.Spacing.HALF);
        row.append (label);
        row.append (toggle);

        status_label = new Gtk.Label ("") {
            wrap = true,
            xalign = 0,
            visible = false
        };
        status_label.add_css_class (Granite.CssClass.DIM);

        progress = new Gtk.ProgressBar () {
            visible = false
        };

        custom_bin.append (row);
        custom_bin.append (status_label);
        custom_bin.append (progress);

        toggle.notify["active"].connect (() => {
            if (!syncing && toggle.active) {
                turn_on.begin ();
            }
        });
    }

    private void show_status (string? text, bool error = false) {
        status_label.visible = text != null;
        status_label.label = text ?? "";
        if (error) {
            status_label.remove_css_class (Granite.CssClass.DIM);
            status_label.add_css_class (Granite.CssClass.ERROR);
        } else {
            status_label.remove_css_class (Granite.CssClass.ERROR);
            status_label.add_css_class (Granite.CssClass.DIM);
        }
    }

    private async void turn_on () {
        if (busy) {
            return;
        }
        busy = true;
        toggle.sensitive = false;
        next_button.sensitive = false;
        show_status (_("Checking the speech models…"));
        try {
            string? output;
            var check = new Subprocess (STDOUT_PIPE | STDERR_SILENCE, "oculus-myna-models", "status");
            yield check.communicate_utf8_async (null, null, out output, null);
            if (!Json.from_string (output ?? "{}").get_object ().get_boolean_member ("complete")) {
                yield download ();
            }

            show_status (_("Starting dictation…"));
            var enable = new Subprocess (STDOUT_SILENCE | STDERR_SILENCE,
                "systemctl", "--user", "enable", "--now", UNITS[0], UNITS[1]);
            yield enable.wait_async ();
            if (!enable.get_successful ()) {
                throw new IOError.FAILED (_("The dictation services did not start."));
            }
            progress.visible = false;
            show_status (_("Dictation is on. Press Super + V in any text field."));
        } catch (Error e) {
            progress.visible = false;
            syncing = true;
            toggle.active = false;
            syncing = false;
            if (metered_megabytes > 0) {
                show_status (_("You're on a metered connection, and the speech models are about %d MB. Turn dictation on in System Settings → Keyboard when you're on another network.").printf (metered_megabytes));
            } else {
                show_status (_("Couldn't turn on dictation: %s You can try again in System Settings → Keyboard.").printf (e.message), true);
            }
        }
        toggle.sensitive = true;
        next_button.sensitive = true;
        busy = false;
    }

    private async void download () throws Error {
        show_status (_("Downloading the speech models. This happens once."));
        progress.fraction = 0;
        progress.visible = true;

        metered_megabytes = 0;
        var process = new Subprocess (STDOUT_PIPE | STDERR_SILENCE, "oculus-myna-models", "install");
        var reader = new DataInputStream (process.get_stdout_pipe ());
        string? failure = null;
        string? line;
        while ((line = yield reader.read_line_async ()) != null) {
            try {
                var object = Json.from_string (line).get_object ();
                if (object.has_member ("fraction")) {
                    progress.fraction = object.get_double_member ("fraction");
                }
                if (object.has_member ("metered")) {
                    metered_megabytes = (int) object.get_int_member ("megabytes");
                }
                if (object.has_member ("error")) {
                    failure = object.get_string_member ("error");
                }
            } catch (Error e) {
                debug ("Unreadable line from oculus-myna-models: %s", line);
            }
        }
        yield process.wait_async ();
        if (metered_megabytes > 0) {
            throw new IOError.FAILED ("metered");
        }
        if (!process.get_successful ()) {
            throw new IOError.FAILED (failure ?? _("The download did not finish. Check your internet connection."));
        }
    }
}
