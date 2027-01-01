import Foundation

/// Follows an app's Swift package products through the packages, to find what ends up in the app.
struct SwiftPackageGraph {
    /// What the app takes from one package.
    struct Use: Equatable {
        var products: Set<String> = []
        var targets: Set<String> = []
        /// Products of other packages it is compiled with.
        var needs: [String: Set<String>] = [:]
        /// Packages that can't be replaced because of this one, with those they need.
        var fromSource: Set<String> = []
        /// Set when the package must be compiled with the app.
        var skipReason: String?
    }

    /// By identity. A package without a manifest is noted, but not followed.
    let manifests: [String: SwiftPackageManifest]
    /// What stored packages depend on. Their manifests name only what is in their files.
    var closures: [String: Set<String>] = [:]
    private(set) var uses: [String: Use] = [:]
    /// Products whose package can't be told.
    private(set) var unknown: Set<String> = []

    init(manifests: [String: SwiftPackageManifest], closures: [String: Set<String>] = [:]) {
        self.manifests = manifests
        self.closures = closures
    }

    mutating func add(product name: String, of identity: String) {
        guard uses[identity, default: Use()].products.insert(name).inserted, let manifest = manifests[identity] else { return }
        guard let product = manifest.products.first(where: { $0.name == name }) else {
            unknown.insert(name)
            return
        }
        if product.isDynamic { skip(identity, "it is a dynamic library") }
        for target in product.targets { add(target: target, of: identity, manifest) }
    }

    private mutating func add(target name: String, of identity: String, _ manifest: SwiftPackageManifest) {
        guard let target = manifest.targets.first(where: { $0.name == name }), uses[identity]?.targets.contains(name) != true else { return }
        switch target.type {
        case "regular", "binary", "system": uses[identity]?.targets.insert(name)
        case "macro":
            skip(identity, "it has macros")
            // They run on the Mac, so what they are made of isn't in the app.
            for dependency in target.dependencies where manifest.isActive(dependency) {
                if let owner = owner(of: dependency, manifest)?.identity { source(owner, neededBy: identity) }
            }
            return
        default: return
        }
        if let usages = target.pluginUsages, !usages.isEmpty {
            skip(identity, "it is compiled with a plugin")
            for package in usages.compactMap(\.package) {
                if let owner = Self.dependency(package, in: manifest, manifests)?.identity { source(owner, neededBy: identity) }
            }
        }
        for dependency in target.dependencies where manifest.isActive(dependency) {
            if case let .product(name, _, hasAliases, _) = dependency, hasAliases { skip(identity, "it renames modules of \(name)") }
            if let own = Self.ownTarget(of: dependency, manifest) {
                add(target: own, of: identity, manifest)
            } else if let owner = owner(of: dependency, manifest) {
                uses[identity]?.needs[owner.identity, default: []].insert(owner.product)
                if manifest.dependencies.contains(where: { $0.identity == owner.identity && $0.hasOwnTraits }) {
                    source(owner.identity, neededBy: identity)
                }
                add(product: owner.product, of: owner.identity)
            } else {
                switch dependency { case let .target(name, _), let .product(name, _, _, _), let .byName(name, _): unknown.insert(name) }
            }
        }
    }

    private mutating func skip(_ identity: String, _ reason: String) {
        if uses[identity]?.skipReason == nil { uses[identity]?.skipReason = reason }
    }

    private mutating func source(_ package: String, neededBy identity: String) {
        let all = closure(of: package)
        uses[identity]?.fromSource.formUnion(all)
    }

    /// The package and all it depends on, whether the app uses it or not.
    func closure(of identity: String) -> Set<String> {
        var result: Set<String> = [], open = [identity]
        while let next = open.popLast() {
            if result.insert(next).inserted { open += closures[next] ?? Set(manifests[next]?.dependencies.map(\.identity) ?? []) }
        }
        return result
    }

    static func ownTarget(of dependency: SwiftPackageManifest.TargetDependency, _ manifest: SwiftPackageManifest) -> String? {
        switch dependency {
        case let .target(name, _): name
        case let .byName(name, _): manifest.targets.contains { $0.name == name } ? name : nil
        case .product: nil
        }
    }

    /// The package and product a target of `manifest` depends on.
    func owner(of dependency: SwiftPackageManifest.TargetDependency, _ manifest: SwiftPackageManifest) -> (identity: String, product: String)? {
        switch dependency {
        case .target: return nil
        case let .product(name, package?, _, _): return Self.dependency(package, in: manifest, manifests).map { ($0.identity, name) }
        case let .product(name, nil, _, _), let .byName(name, _):
            let found = manifest.dependencies.first { other in manifests[other.identity]?.products.contains { $0.name == name } == true }
                ?? Self.dependency(name, in: manifest, manifests)
            return found.map { ($0.identity, name) }
        }
    }

    /// Manifests name a package by its identity, by a name of their own, or by the name in its manifest.
    private static func dependency(
        _ name: String, in manifest: SwiftPackageManifest, _ manifests: [String: SwiftPackageManifest]
    ) -> SwiftPackageManifest.Dependency? {
        manifest.dependencies.first { $0.identity == name.lowercased() || $0.nameForTargetDependencyResolutionOnly == name }
            ?? manifest.dependencies.first { manifests[$0.identity]?.name == name }
    }
}
