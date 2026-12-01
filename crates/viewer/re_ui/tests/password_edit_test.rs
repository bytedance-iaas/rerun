use egui::Vec2;
use re_ui::UiExt as _;

/// Renders the masked and revealed states of [`UiExt::password_edit`] side by side so the
/// eye-toggle's two looks are captured in one snapshot.
#[test]
fn test_password_edit() {
    let mut masked = "super-secret-value".to_owned();
    let mut revealed_text = "super-secret-value".to_owned();

    let mut test_code = |ui: &mut egui::Ui| {
        ui.set_width(380.0);

        ui.label("Masked (default):");
        let mut masked_flag = false;
        ui.password_edit(&mut masked, &mut masked_flag);

        ui.add_space(12.0);

        ui.label("Revealed (eye toggled):");
        let mut revealed_flag = true;
        ui.password_edit(&mut revealed_text, &mut revealed_flag);
    };

    let mut harness = egui_kittest::Harness::builder()
        .with_size(Vec2::new(420.0, 180.0))
        .build_ui(|ui| {
            re_ui::apply_style_and_install_loaders(ui.ctx());
            test_code(ui);
        });

    harness.run();

    harness.snapshot("password_edit");
}
