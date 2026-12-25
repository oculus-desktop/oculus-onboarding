/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/*
 * Oculus Desktop: offer PIN sign-in, on computers with a TPM, to accounts that have no PIN yet, and ask for it to be set
 * up again after a password change. The PIN is set up by the oculus-pin service (see oculus-desktop/oculus-keyring);
 * System Settings → User Accounts changes or removes it.
 */
public class Onboarding.PinView : AbstractOnboardingView {
    private const string SOCKET_PATH = "/run/oculus-pin.sock";
    // Set by the tests to reach a stand-in
    public static string? socket_override;

    private Gtk.PasswordEntry password_entry;
    private Gtk.PasswordEntry pin_entry;
    private Gtk.PasswordEntry confirm_entry;
    private Gtk.Button set_button;
    private Gtk.Label status_label;
    private Gtk.Box form;
    private bool saving = false;

    public enum State {
        // No TPM, or a PIN is set up already
        NOTHING_TO_DO,
        NOT_SET_UP,
        // The password was changed since the PIN was set up
        OUT_OF_DATE
    }

    public bool out_of_date { get; construct; }

    public static State get_state () {
        try {
            var connection = new SocketClient ().connect (new UnixSocketAddress (socket_override ?? SOCKET_PATH));
            var request = new ByteArray ();
            request.append ("status".data);
            request.append ({ 0 });
            request.append (Environment.get_user_name ().data);
            connection.output_stream.write_all (request.data, null);
            connection.socket.shutdown (false, true);

            var reply = new uint8[32];
            size_t length;
            connection.input_stream.read_all (reply[0:31], out length);

            // "ok", then whether PINs are available, then "yes", "no" or "stale", NUL separated
            if (((string) reply) == "ok" && ((string) reply[3:length]) == "yes") {
                switch ((string) reply[7:length]) {
                    case "no":
                        return NOT_SET_UP;
                    case "stale":
                        return OUT_OF_DATE;
                }
            }
        } catch (Error e) {
            debug ("PIN sign-in is not available: %s", e.message);
        }

        return NOTHING_TO_DO;
    }

    public PinView (bool out_of_date) {
        Object (
            out_of_date: out_of_date,
            view_name: "pin",
            description: out_of_date
                ? _("Your password has changed, so your old PIN no longer works. Set it up again with your new password.")
                : _("Unlock this computer with 4 to 12 digits instead of your password. The PIN only works on this computer, and your password keeps working."),
            icon_name: "dialog-password",
            title: out_of_date ? _("Set Up Your PIN Again") : _("Set Up a PIN")
        );
    }

    // Shown on its own, after a password change: "Not Now" forgets the old PIN, so that this is not asked again
    public void show_alone () {
        back_button.label = _("Not Now");
        back_button.action_name = null;
        // It was insensitive along with the action it had, and stays so without this
        back_button.sensitive = true;
        next_button.label = _("Done");
        back_button.clicked.connect (() => {
            send.begin ({ "remove", Environment.get_user_name () }, (obj, res) => {
                send.end (res);
                activate_action ("win.next", null);
            });
        });
    }

    construct {
        password_entry = new Gtk.PasswordEntry () {
            placeholder_text = _("Your password"),
            show_peek_icon = true
        };
        password_entry.update_property_value ({ LABEL }, { _("Your password") });

        pin_entry = new Gtk.PasswordEntry () {
            placeholder_text = _("New PIN"),
            show_peek_icon = true
        };
        pin_entry.update_property_value ({ LABEL }, { _("New PIN") });

        confirm_entry = new Gtk.PasswordEntry () {
            placeholder_text = _("Confirm PIN"),
            show_peek_icon = true
        };
        confirm_entry.update_property_value ({ LABEL }, { _("Confirm PIN") });

        set_button = new Gtk.Button.with_label (_("Set PIN")) {
            halign = END,
            sensitive = false
        };

        form = new Gtk.Box (VERTICAL, 6);
        form.append (password_entry);
        form.append (pin_entry);
        form.append (confirm_entry);
        form.append (set_button);

        status_label = new Gtk.Label ("") {
            wrap = true,
            max_width_chars = 36,
            visible = false
        };

        custom_bin.append (form);
        custom_bin.append (status_label);

        foreach (var entry in new Gtk.PasswordEntry[] { password_entry, pin_entry, confirm_entry }) {
            entry.changed.connect (validate);
            entry.activate.connect (() => {
                if (set_button.sensitive) {
                    save.begin ();
                }
            });
        }

        set_button.clicked.connect (() => save.begin ());
    }

    private static bool is_digits (string text) {
        for (int i = 0; i < text.length; i++) {
            if (!text[i].isdigit ()) {
                return false;
            }
        }

        return true;
    }

    private void show_status (string? text, bool is_error) {
        status_label.label = text ?? "";
        status_label.visible = text != null;
        if (is_error) {
            status_label.add_css_class (Granite.CssClass.ERROR);
        } else {
            status_label.remove_css_class (Granite.CssClass.ERROR);
        }
    }

    private void validate () {
        var pin = pin_entry.text;
        string? problem = null;
        if (!is_digits (pin) || pin.length > 12) {
            problem = _("A PIN is 4 to 12 digits.");
        } else if (pin.length >= 4 && confirm_entry.text.length >= pin.length && confirm_entry.text != pin) {
            problem = _("The PINs do not match.");
        }

        show_status (problem, true);
        set_button.sensitive = !saving && password_entry.text != "" && pin.length >= 4 && pin.length <= 12
            && is_digits (pin) && confirm_entry.text == pin;
    }

    private async void save () {
        saving = true;
        set_button.sensitive = false;

        var result = yield send ({ "enroll", Environment.get_user_name (), password_entry.text, pin_entry.text });
        saving = false;

        switch (result) {
            case "ok":
                password_entry.text = "";
                pin_entry.text = "";
                confirm_entry.text = "";
                form.visible = false;
                if (out_of_date) {
                    back_button.visible = false;
                }
                show_status (_("Your PIN is set. Use it the next time you sign in or unlock the screen."), false);
                return;
            case "wrong-password":
                validate ();
                show_status (_("That is not your password."), true);
                break;
            case "weak-pin":
                validate ();
                show_status (_("Choose a PIN that is harder to guess."), true);
                break;
            case "password-too-long":
                validate ();
                show_status (_("Your password is too long to be used with a PIN."), true);
                break;
            default:
                validate ();
                show_status (_("The PIN could not be set up."), true);
                break;
        }
    }

    // `owned`: Vala does not keep an array alive for a call started with begin ()
    private async string send (owned string[] fields) {
        try {
            var connection = yield new SocketClient ().connect_async (new UnixSocketAddress (socket_override ?? SOCKET_PATH), null);

            var request = new ByteArray ();
            for (int i = 0; i < fields.length; i++) {
                if (i > 0) {
                    request.append ({ 0 });
                }

                request.append (fields[i].data);
            }

            yield connection.output_stream.write_all_async (request.data, Priority.DEFAULT, null, null);
            Memory.set (request.data, 0, request.len);
            connection.socket.shutdown (false, true);

            var reply = new uint8[64];
            size_t length;
            yield connection.input_stream.read_all_async (reply[0:63], Priority.DEFAULT, null, out length);
            return (string) reply;
        } catch (Error e) {
            warning ("Could not reach PIN sign-in: %s", e.message);
            return "error";
        }
    }
}
