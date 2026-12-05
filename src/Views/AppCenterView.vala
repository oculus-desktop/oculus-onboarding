/*-
 * Copyright 2019-2023 elementary, Inc. (https://elementary.io)
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <http://www.gnu.org/licenses/>.
 */

public class Onboarding.AppCenterView : AbstractOnboardingView {
    public AppCenterView () {
        Object (
            view_name: "appcenter",
            description: _("Get the apps you need in Software."),
            icon_name: "system-software-install",
            title: _("Get Some Apps")
        );
    }

    construct {
        var appcenter_image = new Gtk.Image.from_icon_name ("com.oculusdesktop.software") {
            icon_size = Gtk.IconSize.LARGE
        };

        var appcenter_label = new Gtk.Label (_("Browse and install apps in Software")) {
            hexpand = true,
            xalign = 0,
            wrap = true
        };

        var appcenter_box = new Granite.Box (HORIZONTAL, HALF);
        appcenter_box.append (appcenter_image);
        appcenter_box.append (appcenter_label);

        var appcenter_button = new Gtk.Button () {
            child = appcenter_box
        };
        appcenter_button.add_css_class ("text-button");
        appcenter_label.mnemonic_widget = appcenter_button;

        custom_bin.append (appcenter_button);

        appcenter_button.clicked.connect (() => {
            try {
                var appcenter = new DesktopAppInfo ("com.oculusdesktop.software.desktop");
                appcenter.launch (null, null);
            } catch (Error e) {
                critical (e.message);
            }
        });
    }
}
