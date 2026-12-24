#if !BOT_WIDGETS
import Foundation

// A build without the widget sandbox (docs/widgets.md): the calls BotWidgets makes, with nothing behind them. No widget starts there,
// as the script bundles are missing too (BotWidgets.isOn), and messages name their widget with its caption.
struct alkuwidget_callbacks {
    var context: UnsafeMutableRawPointer?
    var event: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void
}

func alkuwidget_new(_ html: String, _ options: String, _ folder: String, _ callbacks: alkuwidget_callbacks) -> OpaquePointer? { nil }
func alkuwidget_start(_ widget: OpaquePointer) {}
func alkuwidget_receive(_ widget: OpaquePointer, _ json: String) {}
func alkuwidget_theme(_ widget: OpaquePointer, _ json: String) {}
func alkuwidget_data(_ widget: OpaquePointer, _ json: String) {}
func alkuwidget_visible(_ widget: OpaquePointer, _ visible: Int32) {}
func alkuwidget_safe_area(_ widget: OpaquePointer, _ json: String) {}
func alkuwidget_viewport(_ widget: OpaquePointer, _ height: Double) {}
func alkuwidget_respond(_ widget: OpaquePointer, _ request: Int32, _ failure: String?, _ result: String?) {}
func alkuwidget_probe(_ widget: OpaquePointer, _ script: String) -> UnsafeMutablePointer<CChar>? { nil }
func alkuwidget_free(_ widget: OpaquePointer) {}
#endif
