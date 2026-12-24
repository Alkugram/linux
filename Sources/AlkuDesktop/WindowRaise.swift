/// How a window that lies behind others comes to the front.
public enum WindowRaise {
    /// On Wayland a window comes forward only with the token of the click that asked for it; without one GNOME says "Window is ready"
    /// and leaves it where it is. A tray menu and a start from a terminal bring none. A window that is newly shown does come to the
    /// front, so one that is on the screen has to be put away first.
    public static func hidesFirst(isWayland: Bool, isShown: Bool, isFront: Bool, token: String?) -> Bool {
        isWayland && isShown && !isFront && token?.isEmpty != false
    }
}
