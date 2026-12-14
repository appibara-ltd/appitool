import Foundation

extension RuntimeReview {
    /// A demo account sign-in on the simulator (`dyn-demo-login`): type the user name and the
    /// password into the app's sign-in screen, tap the submit button and look for the success or
    /// failure text. Opt-in, for a test or sandbox account only.
    ///
    /// The password never goes into a file: the flow reads it from the
    /// `MAESTRO_APPITOOL_DEMO_PASSWORD` variable the runner sets for the Maestro process alone.
    public struct DemoLogin: Sendable, Equatable {
        /// The Maestro flow variable that carries the password.
        public static let passwordVariable = "MAESTRO_APPITOOL_DEMO_PASSWORD"

        public var user: String
        public var password: String
        /// The labels of the user name field, the password field and the submit button.
        public var userField: String
        public var passwordField: String
        public var submit: String
        /// Text that only shows after a successful sign-in, and text that only shows after a rejected one.
        public var successText: String
        public var failureText: String

        public init(
            user: String,
            password: String,
            userField: String = "Email",
            passwordField: String = "Password",
            submit: String = "Sign In",
            successText: String,
            failureText: String
        ) {
            self.user = user
            self.password = password
            self.userField = userField
            self.passwordField = passwordField
            self.submit = submit
            self.successText = successText
            self.failureText = failureText
        }

        /// The `demoLogin` section of `.compliance.json` with the password from the environment.
        /// Throws a `SetupError` naming what is missing.
        ///
        /// Keys: `user`, `successText`, `failureText`, `environment` (`test` or `sandbox`, to confirm
        /// the account is not a production one), and optionally `userField`, `passwordField` and `submit`.
        public static func from(config: PrecheckConfig, password: String?) throws -> DemoLogin {
            guard config.lookup(["demoLogin"]) != nil else {
                throw SetupError("\(config.displayName) has no demoLogin section")
            }
            let environment = config.string("demoLogin", "environment")
            guard environment == "test" || environment == "sandbox" else {
                throw SetupError("demoLogin.environment in \(config.displayName) must be \"test\" or \"sandbox\"; only a test or sandbox account is signed in to")
            }
            guard let password, !password.isEmpty else {
                throw SetupError("APPLE_REVIEW_DEMO_PASSWORD is not set")
            }
            var missing: [String] = []
            func value(_ key: String) -> String {
                let text = config.string("demoLogin", key) ?? ""
                if text.isEmpty { missing.append("demoLogin.\(key)") }
                return text
            }
            let login = DemoLogin(
                user: value("user"),
                password: password,
                userField: config.string("demoLogin", "userField") ?? "Email",
                passwordField: config.string("demoLogin", "passwordField") ?? "Password",
                submit: config.string("demoLogin", "submit") ?? "Sign In",
                successText: value("successText"),
                failureText: value("failureText")
            )
            guard missing.isEmpty else {
                throw SetupError("\(config.displayName) is missing \(missing.joined(separator: ", "))")
            }
            guard login.successText != login.failureText else {
                throw SetupError("demoLogin.successText and demoLogin.failureText must differ")
            }
            let values = [login.user, login.password, login.userField, login.passwordField, login.submit, login.successText, login.failureText]
            guard !values.contains(where: { $0.contains("${") }) else {
                throw SetupError("a demoLogin value contains a Maestro expression (${…}); the sign-in is not attempted")
            }
            return login
        }

        /// The Maestro flow. The user name and labels are written into it; the password is not.
        public func flow(bundleID: String) -> String {
            "appId: \(RuntimeReview.yamlString(bundleID))\n---\n"
                + "- tapOn: \(RuntimeReview.yamlString("^" + RuntimeReview.regexEscaped(userField) + "$"))\n"
                + "- inputText: \(RuntimeReview.yamlString(user))\n"
                + "- tapOn: \(RuntimeReview.yamlString("^" + RuntimeReview.regexEscaped(passwordField) + "$"))\n"
                + "- inputText: \"${\(DemoLogin.passwordVariable)}\"\n"
                + "- tapOn: \(RuntimeReview.yamlString("^" + RuntimeReview.regexEscaped(submit) + "$"))\n"
        }

        /// Whether the sign-in screen is ready: enough labels, the three controls, and no success text yet.
        public func readyToSignIn(_ labels: Set<String>) -> Bool {
            labels.count >= 4 && labels.isSuperset(of: [userField, passwordField, submit]) && !labels.contains(successText)
        }

        /// One attempt's verdict from the labels on screen after the submit tap.
        public func outcome(after labels: Set<String>) -> (Status, String) {
            let success = labels.contains(successText)
            let failure = labels.contains(failureText)
            if labels.count < 4 || (success && failure) {
                return (.skip, "sign-in result ambiguous or the accessibility tree had too little to read")
            }
            if success { return (.pass, "sign-in screen, submit and the success text observed; whether the backend account suits review is not checked") }
            if failure { return (.finding, "the app showed its sign-in failure text after the demo account was submitted") }
            return (.skip, "neither the success nor the failure text was observed")
        }
    }

    public struct SetupError: Error, Sendable, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
    }

    /// The labels (`text`, `accessibilityText`) in a hierarchy, with email addresses redacted, so
    /// a typed user name is never kept. Field labels and button titles survive.
    public static func screenLabels(_ tree: JSONValue) -> Set<String> {
        var labels: Set<String> = []
        var nodes: [JSONValue] = []
        collectNodes(tree, into: &nodes)
        for node in nodes {
            for key in ["text", "accessibilityText"] {
                if let value = node["attributes"]?[key]?.stringValue {
                    labels.insert(scrubText(value.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            }
        }
        labels.remove("")
        return labels
    }

    /// The `dyn-demo-login` record for a run's attempts (nil for an attempt whose launch did not pass).
    public static func demoLoginRecord(_ attempts: [(Status, String)?], freshErases: Int) -> Record {
        var pass = 0, finding = 0, skip = 0
        for attempt in attempts {
            switch attempt?.0 {
            case .some(.pass): pass += 1
            case .some(.finding): finding += 1
            default: skip += 1
            }
        }
        let fresh = freshErases == attempts.count && attempts.count >= 3 ? "fresh erase verified" : "fresh erase not established"
        let (status, summary) = quorum(pass: pass, finding: finding, skip: skip)
        let last = attempts.compactMap { $0?.1 }.last.map { "; last attempt: \($0)" } ?? ""
        return Record(status, "2.1", "dyn-demo-login", "\(summary); explicit sign-in rejections \(finding)\(last); \(fresh)")
    }

    /// A text matched literally inside a Maestro selector, which Maestro reads as a regular expression.
    static func regexEscaped(_ text: String) -> String {
        var out = ""
        for character in text {
            if "\\^$.|?*+()[]{}".contains(character) { out.append("\\") }
            out.append(character)
        }
        return out
    }
}
