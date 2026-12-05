// CGRect, CGPoint and CGSize are used only as plain geometry values. On Linux,
// Foundation provides them with all their members; on Apple platforms the members
// (minX, width, union, ...) live in CoreGraphics, so it is imported there for them.
// No CoreGraphics drawing is used anywhere: rendering is done by `Canvas`.
#if canImport(CoreGraphics)
import CoreGraphics
#endif
