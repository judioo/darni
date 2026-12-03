/// A weak reference to keep in a dictionary or an array: a registry of views or hosts
/// that must not keep them alive (the sidebar's row anchors, the hover preview's cells).
struct Weak<Value: AnyObject> {
    weak var value: Value?
    init(_ value: Value) { self.value = value }
}
