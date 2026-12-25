# Built only for `meson test`
foreach schema : [
    meson.project_source_root() / 'data' / meson.project_name() + '.gschema.xml',
    'others.gschema.xml',
]
    configure_file(input: schema, output: '@PLAINNAME@', copy: true)
endforeach

schemas = custom_target(
    'test-schemas',
    output: 'gschemas.compiled',
    command: [find_program('glib-compile-schemas'), '--strict', '--targetdir=@OUTDIR@', meson.current_build_dir()],
    build_by_default: false,
)

# Everything but the application and its main()
tested = []
foreach file : vala_files
    if file != 'Application.vala'
        tested += meson.project_source_root() / 'src' / file
    endif
endforeach

test('onboarding', executable(
    'test-onboarding',
    'OnboardingTest.vala',
    'Helpers.vala',
    tested,
    asresources,
    config_file,
    dependencies: dependencies,
    build_by_default: false,
), env: {'GSETTINGS_SCHEMA_DIR': meson.current_build_dir(), 'GSETTINGS_BACKEND': 'memory'}, depends: schemas)
