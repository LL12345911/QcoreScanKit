"""桌面 GUI：表格列宽可调与状态联动显隐回归测试。"""

from __future__ import annotations

import unittest

from tests._qt_helpers import close_app, make_app, qt_available


@unittest.skipUnless(qt_available(), "当前环境未安装 PySide6")
class GuiStateAndColumnsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.qt_app, cls.app, cls.tmp, cls.tmp_path, cls.plugin_dir = make_app("qcore_gui_state_")

    @classmethod
    def tearDownClass(cls):
        close_app(cls.qt_app, cls.app, cls.tmp)

    def test_01_all_tree_columns_are_user_resizable(self):
        from PySide6.QtWidgets import QHeaderView

        tabs = self.app.tab_instances
        trees = [
            tabs["attack"].history_tree,
            tabs["plugins"].plugin_tree,
            tabs["plugins"].tool_tree,
            tabs["batch"].file_tree,
            tabs["batch"].result_tree,
            tabs["api"].tree,
        ]
        for tree in trees:
            with self.subTest(tree=tree.objectName() or tree.headerItem().text(0)):
                header = tree.header()
                self.assertFalse(header.stretchLastSection())
                for col in range(tree.columnCount()):
                    self.assertEqual(header.sectionResizeMode(col), QHeaderView.ResizeMode.Interactive)
                    old_width = header.sectionSize(col)
                    new_width = max(60, min(500, old_width + 23))
                    header.resizeSection(col, new_width)
                    self.assertEqual(header.sectionSize(col), new_width)

    def test_02_generate_source_state_hides_inactive_controls(self):
        gen = self.app.tab_instances["generate"]
        gen.blank_radio.setChecked(True)
        self.assertFalse(gen.size_box.isHidden())
        self.assertTrue(gen.carrier_picker.isHidden())
        self.assertFalse(gen.carrier_picker.isEnabled())
        gen.custom_radio.setChecked(True)
        self.assertTrue(gen.size_box.isHidden())
        self.assertFalse(gen.carrier_picker.isHidden())
        self.assertTrue(gen.carrier_picker.isEnabled())

    def test_03_blind_page_source_and_mode_show_only_relevant_controls(self):
        tab = self.app.tab_instances["blind"]
        tab.fixed_blank_radio.setChecked(True)
        self.assertFalse(tab.fixed_size_widget.isHidden())
        self.assertTrue(tab.fixed_carrier.isHidden())
        tab.fixed_custom_radio.setChecked(True)
        self.assertTrue(tab.fixed_size_widget.isHidden())
        self.assertFalse(tab.fixed_carrier.isHidden())
        self.assertTrue(tab.fixed_save_payload_btn.isHidden())
        tab.fixed_blank_radio.setChecked(True)

        tab.free_raw_radio.setChecked(True)
        self.assertFalse(tab.free_extract_raw_bits_edit.isHidden())
        self.assertTrue(tab.free_extract_binary_bits_edit.isHidden())
        self.assertTrue(tab.free_extract_w_edit.isHidden())
        tab.free_bits_radio.setChecked(True)
        self.assertFalse(tab.free_extract_bits_count_edit.isHidden())
        self.assertTrue(tab.free_extract_raw_bits_edit.isHidden())
        tab.free_image_radio.setChecked(True)
        self.assertFalse(tab.free_extract_w_edit.isHidden())
        self.assertFalse(tab.free_extract_h_edit.isHidden())
        self.assertTrue(tab.free_save_img_btn.isHidden())
        tab.free_binary_radio.setChecked(True)
        self.assertFalse(tab.free_extract_binary_bits_edit.isHidden())
        self.assertTrue(tab.free_extract_w_edit.isHidden())
        self.assertTrue(tab.free_save_bytes_btn.isHidden())
        tab.free_raw_radio.setChecked(True)

    def test_04_extract_page_modes_hide_irrelevant_options(self):
        ext = self.app.tab_instances["extract"]
        ext.show_adv.setChecked(True)
        ext.mode.setCurrentIndex(0)
        self.assertFalse(ext.geometry_search_cb.isHidden())
        self.assertFalse(ext.confidence_cb.isHidden())
        self.assertFalse(ext.show_adv.isHidden())
        self.assertFalse(ext.adv_frame.isHidden())

        ext.mode.setCurrentIndex(1)
        self.assertTrue(ext.geometry_search_cb.isHidden())
        self.assertFalse(ext.confidence_cb.isHidden())
        self.assertFalse(ext.adv_frame.isHidden())

        ext.mode.setCurrentIndex(2)
        self.assertTrue(ext.geometry_search_cb.isHidden())
        self.assertTrue(ext.confidence_cb.isHidden())
        self.assertTrue(ext.show_adv.isHidden())
        self.assertTrue(ext.adv_frame.isHidden())

        ext.mode.setCurrentIndex(3)
        self.assertTrue(ext.show_adv.isHidden())
        ext.mode.setCurrentIndex(0)

    def test_05_batch_page_sections_follow_operation_and_carrier_mode(self):
        bat = self.app.tab_instances["batch"]
        bat.operation.setCurrentIndex(0)
        bat._sync_operation()
        self.assertTrue(bat.output_dir.isHidden())
        self.assertTrue(bat.gen_top_widget.isHidden())
        self.assertTrue(bat.template_widget.isHidden())
        self.assertTrue(bat.gen_mode_row.isHidden())
        self.assertTrue(bat.size_widget.isHidden())
        self.assertTrue(bat.gen_adv_widget.isHidden())
        self.assertFalse(bat.extract_adv_widget.isHidden())
        self.assertTrue(bat.cancel_btn.isHidden())

        bat.operation.setCurrentIndex(1)
        bat._sync_operation()
        self.assertFalse(bat.output_dir.isHidden())
        self.assertFalse(bat.gen_top_widget.isHidden())
        self.assertFalse(bat.template_widget.isHidden())
        self.assertFalse(bat.gen_mode_row.isHidden())
        self.assertFalse(bat.gen_adv_widget.isHidden())
        self.assertTrue(bat.extract_adv_widget.isHidden())
        self.assertTrue(bat.size_widget.isHidden())
        bat.generate_mode.setCurrentIndex(1)
        bat._sync_operation()
        self.assertFalse(bat.size_widget.isHidden())
        bat.generate_mode.setCurrentIndex(0)
        bat._sync_operation()
        self.assertTrue(bat.size_widget.isHidden())
        self.assertTrue(bat.save_all_images_btn.isHidden())

    def test_06_capacity_codegen_plugins_and_api_state_visibility(self):
        cap = self.app.tab_instances["capacity"]
        cap.use_capacity.setChecked(True)
        self.assertTrue(cap.capacity_bytes_label.isHidden())
        self.assertTrue(cap.capacity_bytes_edit.isHidden())
        cap.use_capacity.setChecked(False)
        self.assertFalse(cap.capacity_bytes_edit.isHidden())
        self.assertTrue(cap.capacity_bytes_edit.isEnabled())

        code = self.app.tab_instances["codegen"]
        code.logo_shape.setCurrentIndex(code.logo_shape.findData("circle"))
        self.assertTrue(code.logo_radius_label.isHidden())
        self.assertTrue(code.logo_radius.isHidden())
        code.logo_shape.setCurrentIndex(code.logo_shape.findData("rounded"))
        self.assertFalse(code.logo_radius_label.isHidden())
        self.assertFalse(code.logo_radius.isHidden())
        code.custom_eye.setChecked(False)
        self.assertTrue(code.eye_frame_label.isHidden())
        self.assertTrue(code.eye_frame_color.isHidden())
        self.assertTrue(code.eye_ball_color.isHidden())
        code.custom_eye.setChecked(True)
        self.assertFalse(code.eye_frame_color.isHidden())

        plugins = self.app.tab_instances["plugins"]
        plugins.plugin_tree.clearSelection()
        plugins.plugin_tree.setCurrentItem(None)
        plugins._update_uninstall_state()
        self.assertTrue(plugins.uninstall_btn.isHidden())
        if plugins.plugin_tree.topLevelItemCount():
            plugins.plugin_tree.setCurrentItem(plugins.plugin_tree.topLevelItem(0))
            plugins._update_uninstall_state()
            self.assertFalse(plugins.uninstall_btn.isHidden())

        api = self.app.tab_instances["api"]
        api.source_url_radio.setChecked(True)
        self.assertFalse(api.url_text_box.isHidden())
        self.assertTrue(api.api_box.isHidden())
        self.assertTrue(api.preview_btn.isHidden())
        api.source_api_radio.setChecked(True)
        self.assertFalse(api.api_box.isHidden())
        self.assertFalse(api.preview_btn.isHidden())
        api._set_running(True)
        self.assertTrue(api.run_btn.isHidden())
        self.assertTrue(api.preview_btn.isHidden())
        self.assertFalse(api.cancel_btn.isHidden())
        self.assertTrue(api.cancel_btn.isEnabled())
        api._set_running(False)
        self.assertFalse(api.run_btn.isHidden())
        self.assertTrue(api.cancel_btn.isHidden())
        self.assertTrue(api.run_btn.isEnabled())


if __name__ == "__main__":
    unittest.main()
