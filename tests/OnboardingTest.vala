// The setup pages, with stand-ins for every program and service they drive

private string home;
private string bin;
private string pin_reply;
private GenericArray<string> pin_requests;
private Gtk.Application app;
private DBusConnection? tailscale_bus = null;

// What the stand-ins read and write, which no case may inherit from another
private const string[] STATE = {
    "codecs", "flatpak.fail", "flatpak.log", "flatpak.remotes", "myna.code", "myna.install", "myna.status", "opened",
    "pkexec.code", "pkexec.log", "systemctl.enabled", "systemctl.log"
};

private const string[] SCHEMAS = {
    "io.elementary.settings-daemon.housekeeping",
    "org.gnome.settings-daemon.plugins.color",
    "io.elementary.settings-daemon.prefers-color-scheme",
    "io.elementary.settings-daemon.interface",
    "io.elementary.appcenter.settings",
    "io.elementary.settings-daemon.system-update",
    "com.canonical.Myna.Dictation",
    "io.elementary.onboarding",
};

private void program (string name, string script) {
    var path = Path.build_filename (bin, name);
    try {
        FileUtils.set_contents (path, "#!/bin/sh\n" + script);
    } catch (FileError e) {
        error ("%s", e.message);
    }
    FileUtils.chmod (path, 0700);
}

private void put (string name, string contents) {
    try {
        FileUtils.set_contents (Path.build_filename (home, name), contents);
    } catch (FileError e) {
        error ("%s", e.message);
    }
}

private string get_text (string name) {
    string contents = "";
    try {
        FileUtils.get_contents (Path.build_filename (home, name), out contents);
    } catch (FileError e) {
        return "";
    }
    return contents;
}

private void forget (string name) {
    FileUtils.unlink (Path.build_filename (home, name));
}

private void settle (uint ms = 150) {
    var until = get_monotonic_time () + ms * 1000;
    while (get_monotonic_time () < until) {
        MainContext.default ().iteration (false);
        Thread.usleep (2000);
    }
}

// The PIN service answers from a thread: the page asks it for its state with blocking calls
private void start_pin_service (string path) {
    var listener = new SocketListener ();
    try {
        listener.add_address (
            new UnixSocketAddress (path), SocketType.STREAM, SocketProtocol.DEFAULT, null, null
        );
    } catch (Error e) {
        error ("%s", e.message);
    }
    new Thread<void*> ("pin", () => {
        while (true) {
            try {
                var connection = listener.accept ();
                var fields = new StringBuilder ();
                var byte = new uint8[1];
                while (connection.input_stream.read (byte) == 1) {
                    fields.append_c (byte[0] == 0 ? '|' : (char) byte[0]);
                }
                pin_requests.add (fields.str);
                var reply = new ByteArray ();
                foreach (var c in pin_reply.data) {
                    reply.append ({ c == '|' ? (uint8) 0 : c });
                }
                connection.output_stream.write_all (reply.data, null);
                connection.close ();
            } catch (Error e) {
                error ("%s", e.message);
            }
        }
    });
}

private Gtk.Switch[] switches (Gtk.Widget page) {
    Gtk.Switch[] found = {};
    var widgets = all (page, typeof (Gtk.Switch));
    for (int i = 0; i < widgets.length; i++) {
        found += (Gtk.Switch) widgets[i];
    }
    return found;
}

private bool shows (Gtk.Widget page, string fragment) {
    var labels = all (page, typeof (Gtk.Label));
    for (int i = 0; i < labels.length; i++) {
        var label = (Gtk.Label) labels[i];
        if (label.visible && label.label.contains (fragment)) {
            return true;
        }
    }
    return false;
}

private void pin_state_comes_from_the_service () {
    pin_reply = "ok|yes|no";
    assert_true (Onboarding.PinView.get_state () == NOT_SET_UP);
    assert_true (pin_requests[pin_requests.length - 1].has_prefix ("status|"));
    pin_reply = "ok|yes|stale";
    assert_true (Onboarding.PinView.get_state () == OUT_OF_DATE);
    pin_reply = "ok|yes|yes";
    assert_true (Onboarding.PinView.get_state () == NOTHING_TO_DO);
    pin_reply = "ok|no|no";
    assert_true (Onboarding.PinView.get_state () == NOTHING_TO_DO);

    var path = Onboarding.PinView.socket_override;
    Onboarding.PinView.socket_override = path + ".missing";
    assert_true (Onboarding.PinView.get_state () == NOTHING_TO_DO);
    Onboarding.PinView.socket_override = path;
}

private void pin_is_checked_before_it_is_sent () {
    var page = new Onboarding.PinView (false);
    var entries = all (page, typeof (Gtk.PasswordEntry));
    var password = (Gtk.PasswordEntry) entries[0];
    var pin = (Gtk.PasswordEntry) entries[1];
    var confirm = (Gtk.PasswordEntry) entries[2];
    var set = button_labelled (page, "Set PIN");

    password.text = "secret";
    pin.text = "12a4";
    assert_true (shows (page, "A PIN is 4 to 12 digits."));
    assert_false (set.sensitive);
    pin.text = "2580";
    confirm.text = "2581";
    assert_true (shows (page, "The PINs do not match."));
    assert_false (set.sensitive);
    confirm.text = "2580";
    assert_false (shows (page, "The PINs do not match."));
    assert_true (set.sensitive);

    string[] replies = { "wrong-password", "weak-pin", "password-too-long", "nonsense" };
    string[] messages = {
        "That is not your password.", "Choose a PIN that is harder to guess.",
        "Your password is too long to be used with a PIN.", "The PIN could not be set up."
    };
    for (int i = 0; i < replies.length; i++) {
        pin_reply = replies[i];
        set.clicked ();
        wait_for (() => shows (page, messages[i]));
        assert_true (set.sensitive);
    }

    pin_reply = "ok";
    set.clicked ();
    wait_for (() => shows (page, "Your PIN is set."));
    assert_cmpstr (
        pin_requests[pin_requests.length - 1], EQ,
        "enroll|%s|secret|2580".printf (Environment.get_user_name ())
    );
    // Nothing secret is left in the fields
    assert_cmpstr (password.text + pin.text + confirm.text, EQ, "");
}

private void not_now_forgets_the_old_pin () {
    var page = new Onboarding.PinView (true);
    var window = new Gtk.ApplicationWindow (app) { child = page };
    var next = new SimpleAction ("next", null);
    var moved_on = 0;
    next.activate.connect (() => moved_on++);
    window.add_action (next);
    page.show_alone ();

    pin_reply = "ok";
    var button = button_labelled (page, "Not Now");
    assert_true (button.sensitive);
    button.clicked ();
    wait_for (() => moved_on == 1);
    assert_cmpstr (pin_requests[pin_requests.length - 1], EQ, "remove|%s".printf (Environment.get_user_name ()));
    window.destroy ();
}

private void software_sources_follow_flatpak () {
    forget ("flatpak.log");
    put ("flatpak.remotes", "oculus\tsystem\nflathub\tsystem\nfedora\tsystem,disabled\n");
    forget ("codecs");
    var page = new Onboarding.SoftwareSourcesView ();
    var rows = switches (page);
    assert_cmpint (rows.length, EQ, 3); // codecs, Fedora, Flathub: no FlatPark definition is shipped here
    wait_for (() => rows[2].active);
    assert_false (rows[0].active);
    assert_false (rows[1].active);
    assert_true (shows (page, "aren't reviewed or supported"));

    rows[1].active = true;
    wait_for (() => "remote-modify --enable --system --prio=0" in get_text ("flatpak.log") && rows[1].sensitive);
    assert_true ("remote-add --if-not-exists --system --prio=0" in get_text ("flatpak.log"));

    rows[2].active = false;
    wait_for (() => "remote-delete --system flathub" in get_text ("flatpak.log") && rows[2].sensitive);
    assert_false (shows (page, "aren't reviewed or supported"));

    rows[0].active = true;
    wait_for (() => "install --system --noninteractive -y oculus com.oculusdesktop.ExtraCodecs"
        in get_text ("flatpak.log") && rows[0].sensitive);

    // A refused password puts the switch back and says why
    put ("flatpak.fail", "Operation not allowed for user");
    rows[0].active = false;
    wait_for (() => shows (page, "needs an administrator's password"));
    assert_true (rows[0].active);
    put ("flatpak.fail", "Could not resolve host");
    rows[0].active = false;
    wait_for (() => shows (page, "Check your network connection"));
    assert_true (rows[0].active);
    forget ("flatpak.fail");
}

private void dictation_downloads_then_starts () {
    forget ("systemctl.log");
    put ("myna.status", "{\"complete\": false}");
    put ("myna.install", "{\"fraction\": 0.5}\nnot json\n{\"fraction\": 1.0}\n");
    put ("myna.code", "0");
    var page = new Onboarding.DictationView ();
    var toggle = switches (page)[0];
    var bar = (Gtk.ProgressBar) all (page, typeof (Gtk.ProgressBar))[0];
    toggle.active = true;
    wait_for (() => shows (page, "Dictation is on."));
    assert_true (toggle.active);
    assert_true (bar.fraction == 1.0);
    assert_false (bar.visible);
    assert_true ("--user enable --now myna.service myna-server.service" in get_text ("systemctl.log"));
}

private void dictation_explains_failures () {
    put ("myna.status", "{\"complete\": false}");
    put ("myna.install", "{\"error\": \"Disk full.\"}\n");
    put ("myna.code", "1");
    var page = new Onboarding.DictationView ();
    var toggle = switches (page)[0];
    toggle.active = true;
    wait_for (() => shows (page, "Couldn't turn on dictation: Disk full."));
    assert_false (toggle.active);
    assert_true (toggle.sensitive);

    put ("myna.install", "{\"metered\": true, \"megabytes\": 640}\n");
    toggle.active = true;
    wait_for (() => shows (page, "about 640 MB"));
    assert_false (toggle.active);
}

private void dictation_is_not_offered_when_already_on () {
    put ("systemctl.enabled", "disabled");
    assert_true (Onboarding.DictationView.available ());
    put ("systemctl.enabled", "enabled");
    assert_false (Onboarding.DictationView.available ());
    put ("systemctl.enabled", "disabled");
}

[DBus (name = "com.oculusdesktop.Tailscale1")]
public class FakeTailscale : Object {
    public string state { owned get { return current; } }
    [DBus (name = "AuthURL")]
    public string auth_url { owned get; default = "https://login.example/a"; }

    [DBus (visible = false)]
    public string current = "Disabled";
    [DBus (visible = false)]
    public uint ups = 0;
    [DBus (visible = false)]
    public DBusConnection bus;

    public void up () throws Error {
        ups++;
    }

    [DBus (visible = false)]
    public void change (string state) {
        current = state;
        var changed = new VariantBuilder (new VariantType ("a{sv}"));
        changed.add ("{sv}", "State", new Variant.string (state));
        try {
            bus.emit_signal (
                null, "/com/oculusdesktop/Tailscale1", "org.freedesktop.DBus.Properties", "PropertiesChanged",
                new Variant ("(sa{sv}as)", "com.oculusdesktop.Tailscale1", changed, null)
            );
        } catch (Error e) {
            error ("%s", e.message);
        }
    }
}

private FakeTailscale tailscale;

private DBusConnection start_tailscale () {
    try {
        var bus = new DBusConnection.for_address_sync (
            test_bus.get_bus_address (),
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION
        );
        tailscale = new FakeTailscale ();
        tailscale.bus = bus;
        bus.register_object ("/com/oculusdesktop/Tailscale1", tailscale);
        Bus.own_name_on_connection (bus, "com.oculusdesktop.tailscale", BusNameOwnerFlags.NONE);
        settle ();
        return bus;
    } catch (Error e) {
        error ("%s", e.message);
    }
}

private void reset_settings () {
    var source = SettingsSchemaSource.get_default ();
    foreach (unowned var id in SCHEMAS) {
        var schema = source.lookup (id, true);
        if (schema == null) {
            error ("No schema %s", id);
        }
        var settings = new Settings.full (schema, null, null);
        foreach (unowned var key in schema.list_keys ()) {
            settings.reset (key);
        }
    }
}

private void tailscale_signs_in () {
    forget ("pkexec.log");
    forget ("opened");
    put ("pkexec.code", "0");
    tailscale.current = "Disabled";
    var page = new Onboarding.TailscaleView ();
    var toggle = switches (page)[0];
    settle ();
    assert_false (toggle.active);

    ((Gtk.Expander) all (page, typeof (Gtk.Expander))[0]).expanded = true;
    ((Gtk.Entry) all (page, typeof (Gtk.Entry))[0]).text = " https://hs.example ";
    toggle.active = true;
    wait_for (() => tailscale.ups == 1);
    assert_true ("enable" in get_text ("pkexec.log"));
    assert_true ("set-server https://hs.example" in get_text ("pkexec.log"));

    tailscale.change ("NeedsLogin");
    wait_for (() => shows (page, "sign in in your browser"));
    assert_true (button_labelled (page, "Open Sign-In Page").visible);
    // The sign-in page is opened for the person
    wait_for (() => get_text ("opened") == "https://login.example/a\n");

    tailscale.change ("NeedsMachineAuth");
    wait_for (() => shows (page, "administrator to approve"));
    tailscale.change ("Running");
    wait_for (() => shows (page, "Connected to your tailnet."));
    assert_false (button_labelled (page, "Open Sign-In Page").visible);

    toggle.active = false;
    wait_for (() => "disable" in get_text ("pkexec.log") && toggle.sensitive);
    assert_false (toggle.active);
}

private void tailscale_switch_returns_when_it_cannot_change () {
    tailscale.current = "Disabled";
    var page = new Onboarding.TailscaleView ();
    var toggle = switches (page)[0];
    settle ();

    // A dismissed password prompt is not an error
    put ("pkexec.code", "126");
    toggle.active = true;
    wait_for (() => toggle.sensitive && !toggle.active);
    assert_false (shows (page, "Couldn't change Tailscale."));

    put ("pkexec.code", "1");
    toggle.active = true;
    wait_for (() => shows (page, "Couldn't change Tailscale."));
    assert_false (toggle.active);
}

private void preferences_are_saved_as_they_are_chosen () {
    var housekeeping = new Settings ("io.elementary.settings-daemon.housekeeping");
    housekeeping.set_uint ("old-files-age", 14);
    var page = new Onboarding.HouseKeepingView ();
    assert_true ("after 14 days" in page.description);
    housekeeping.set_uint ("old-files-age", 1);
    wait_for (() => "after 1 day " in page.description);
    var checks = all (page, typeof (Gtk.CheckButton));
    ((Gtk.CheckButton) checks[0]).active = true;
    assert_true (housekeeping.get_boolean ("cleanup-downloads-folder"));
    assert_false (housekeeping.get_boolean ("cleanup-temp-folder"));

    var night = new Onboarding.NightLightView ();
    switches (night)[0].active = true;
    assert_true (new Settings ("org.gnome.settings-daemon.plugins.color").get_boolean ("night-light-enabled"));

    var updates = new Onboarding.UpdatesView ();
    var update_checks = all (updates, typeof (Gtk.CheckButton));
    ((Gtk.CheckButton) update_checks[1]).active = true;
    assert_true (new Settings ("io.elementary.settings-daemon.system-update").get_boolean ("automatic-updates"));
    assert_false (new Settings ("io.elementary.appcenter.settings").get_boolean ("automatic-updates"));
}

private void the_look_is_saved () {
    var settings = new Settings ("io.elementary.settings-daemon.prefers-color-scheme");
    settings.set_string ("color-scheme", "prefer-dark");
    var page = new Onboarding.StyleView ();
    var checks = all (page, typeof (Gtk.CheckButton));
    var light = (Gtk.CheckButton) checks[0];
    var dark = (Gtk.CheckButton) checks[1];
    var scheduled = (Gtk.CheckButton) checks[2];
    assert_true (dark.active);

    scheduled.active = true;
    assert_cmpstr (settings.get_string ("prefer-dark-schedule"), EQ, "sunset-to-sunrise");
    light.active = true;
    assert_cmpstr (settings.get_string ("prefer-dark-schedule"), EQ, "disabled");
    assert_cmpstr (settings.get_string ("color-scheme"), EQ, "no-preference");

    // Teal goes by the stylesheet's name for it
    var teal = (Gtk.CheckButton) checks[4];
    assert_cmpstr (teal.action_target.get_string (), EQ, "mint");
}

private string[] page_names () {
    string[] names = {};
    for (uint i = 0; i < Onboarding.MainWindow.pages.get_n_items (); i++) {
        names += ((Onboarding.AbstractOnboardingView) Onboarding.MainWindow.pages.get_item (i)).view_name;
    }
    return names;
}

private Onboarding.MainWindow open_window (string[] viewed) {
    Onboarding.MainWindow.pages.remove_all ();
    Onboarding.MainWindow.settings.set_strv ("viewed", viewed);
    var window = new Onboarding.MainWindow () { application = app };
    window.present ();
    settle ();
    return window;
}

private string visible_page (Gtk.Widget window) {
    var view = (Adw.NavigationView) all (window, typeof (Adw.NavigationView))[0];
    return ((Onboarding.AbstractOnboardingView) view.visible_page).view_name;
}

private void a_new_account_walks_through_every_page () {
    pin_reply = "ok|yes|no";
    put ("systemctl.enabled", "disabled");
    put ("flatpak.remotes", "");
    var window = open_window ({});
    var names = page_names ();
    assert_cmpstr (
        string.joinv (",", names), EQ,
        "welcome,pin,night-light,housekeeping,onlineaccounts,appcenter,software-sources,tailscale,dictation,updates,finish"
    );
    assert_cmpstr (visible_page (window), EQ, "welcome");
    ((ActionGroup) window).activate_action ("next", null);
    wait_for (() => visible_page (window) == "pin");
    wait_for (() => "pin" in Onboarding.MainWindow.settings.get_strv ("viewed"));
    ((ActionGroup) window).activate_action ("back", null);
    wait_for (() => visible_page (window) == "welcome");

    // Skip All marks everything as seen and goes to the end
    ((ActionGroup) window).activate_action ("skip", null);
    wait_for (() => visible_page (window) == "finish");
    var viewed = Onboarding.MainWindow.settings.get_strv ("viewed");
    foreach (var name in names) {
        assert_true (name in viewed);
    }
    window.destroy ();
}

private void a_returning_account_is_asked_only_what_is_new () {
    pin_reply = "ok|yes|stale";
    string[] viewed = {
        "welcome", "night-light", "housekeeping", "onlineaccounts", "appcenter", "software-sources", "tailscale",
        "dictation", "updates", "finish", "style"
    };
    var window = open_window (viewed);
    // Only the PIN, which the password change broke
    assert_cmpstr (string.joinv (",", page_names ()), EQ, "pin");
    assert_cmpstr (visible_page (window), EQ, "pin");
    assert_nonnull (button_labelled (window, "Not Now"));
    window.destroy ();
}

private class Fixture {
    private unowned TestFunc body;
    private bool ready = false;

    public Fixture (TestFunc body) {
        this.body = body;
    }

    public void set_up () {
        pin_requests = new GenericArray<string> ();
        pin_reply = "ok";
        tailscale_bus = start_tailscale ();
        ready = true;
    }

    public void run () {
        body ();
    }

    // GLib also calls this when it frees a case that never ran
    public void tear_down () {
        if (!ready) {
            return;
        }
        ready = false;
        foreach (var window in Gtk.Window.list_toplevels ()) {
            window.destroy ();
        }
        Onboarding.MainWindow.pages.remove_all ();
        reset_settings ();
        try {
            tailscale_bus.close_sync ();
        } catch (Error e) {
            error ("%s", e.message);
        }
        tailscale_bus = null;
        foreach (unowned var name in STATE) {
            forget (name);
        }
    }
}

private GenericArray<Fixture> fixtures;

private void add (TestSuite suite, string name, TestFunc body) {
    var fixture = new Fixture (body);
    fixtures.add (fixture);
    suite.add (new TestCase (name, fixture.set_up, (TestFixtureFunc) fixture.run, fixture.tear_down));
}

public static int main (string[] args) {
    try {
        home = DirUtils.make_tmp ("onboarding-test-XXXXXX");
    } catch (FileError e) {
        error ("%s", e.message);
    }
    bin = Path.build_filename (home, "bin");
    var remotes = Path.build_filename (home, "remotes");
    var data = Path.build_filename (home, "data");
    DirUtils.create_with_parents (bin, 0700);
    DirUtils.create_with_parents (remotes, 0700);
    DirUtils.create_with_parents (Path.build_filename (data, "applications"), 0700);
    DirUtils.create_with_parents (Path.build_filename (home, "config"), 0700);

    Environment.set_variable ("HOME", home, true);
    Environment.set_variable ("XDG_CONFIG_HOME", Path.build_filename (home, "config"), true);
    Environment.set_variable ("XDG_DATA_HOME", data, true);
    Environment.set_variable ("PATH", bin + ":" + Environment.get_variable ("PATH"), true);

    program ("flatpak", """echo "$@" >> "$HOME/flatpak.log"
case "$1" in
remotes) cat "$HOME/flatpak.remotes" ;;
info) test -e "$HOME/codecs" ;;
*) if [ -e "$HOME/flatpak.fail" ]; then cat "$HOME/flatpak.fail" >&2; exit 1; fi ;;
esac
""");
    program ("oculus-myna-models", """case "$1" in
status) cat "$HOME/myna.status" ;;
install) cat "$HOME/myna.install"; exit "$(cat "$HOME/myna.code")" ;;
esac
""");
    program ("systemctl", """echo "$@" >> "$HOME/systemctl.log"
if [ "$2" = is-enabled ]; then cat "$HOME/systemctl.enabled"; fi
""");
    program ("pkexec", """shift
echo "$@" >> "$HOME/pkexec.log"
exit "$(cat "$HOME/pkexec.code")"
""");
    program ("tailscale", "exit 0\n");
    program ("com.oculusdesktop.software", "exit 0\n");
    program ("browser", "echo \"$1\" >> \"$HOME/opened\"\n");
    // Links open in the stand-in browser, never in a real one
    put ("data/applications/test-browser.desktop",
        "[Desktop Entry]\nType=Application\nName=Test\nExec=%s %%u\nMimeType=x-scheme-handler/https;\n".printf (
            Path.build_filename (bin, "browser")));
    put ("config/mimeapps.list", "[Default Applications]\nx-scheme-handler/https=test-browser.desktop\n");
    put ("remotes/flathub.flatpakrepo", "");
    put ("remotes/fedora.flatpakrepo", "");

    pin_requests = new GenericArray<string> ();

    if (!start_display_and_bus ()) {
        return 77;
    }
    Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);

    Onboarding.PinView.socket_override = Path.build_filename (home, "pin.sock");
    Onboarding.SoftwareSourcesView.remotes_override = remotes;
    Onboarding.TailscaleView.helper_override = Path.build_filename (bin, "tailscale");
    start_pin_service (Onboarding.PinView.socket_override);
    Granite.init ();
    try {
        app = new Gtk.Application ("com.oculusdesktop.onboarding.test", ApplicationFlags.NON_UNIQUE);
        app.register ();
    } catch (Error e) {
        error ("%s", e.message);
    }
    // The pages share the window class's settings and page list
    typeof (Onboarding.MainWindow).class_ref ();

    fixtures = new GenericArray<Fixture> ();
    var pin_suite = new TestSuite ("pin");
    add (pin_suite, "state", pin_state_comes_from_the_service);
    add (pin_suite, "set", pin_is_checked_before_it_is_sent);
    add (pin_suite, "not-now", not_now_forgets_the_old_pin);
    TestSuite.get_root ().add_suite ((owned) pin_suite);
    var software_suite = new TestSuite ("software");
    add (software_suite, "sources", software_sources_follow_flatpak);
    TestSuite.get_root ().add_suite ((owned) software_suite);
    var dictation_suite = new TestSuite ("dictation");
    add (dictation_suite, "on", dictation_downloads_then_starts);
    add (dictation_suite, "failures", dictation_explains_failures);
    add (dictation_suite, "available", dictation_is_not_offered_when_already_on);
    TestSuite.get_root ().add_suite ((owned) dictation_suite);
    var tailscale_suite = new TestSuite ("tailscale");
    add (tailscale_suite, "sign-in", tailscale_signs_in);
    add (tailscale_suite, "refused", tailscale_switch_returns_when_it_cannot_change);
    TestSuite.get_root ().add_suite ((owned) tailscale_suite);
    var preferences_suite = new TestSuite ("preferences");
    add (preferences_suite, "saved", preferences_are_saved_as_they_are_chosen);
    add (preferences_suite, "look", the_look_is_saved);
    TestSuite.get_root ().add_suite ((owned) preferences_suite);
    var window_suite = new TestSuite ("window");
    add (window_suite, "new-account", a_new_account_walks_through_every_page);
    add (window_suite, "returning", a_returning_account_is_asked_only_what_is_new);
    TestSuite.get_root ().add_suite ((owned) window_suite);
    var result = Test.run ();
    test_bus.stop ();
    return result;
}
