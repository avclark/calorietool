import SwiftUI

/// First launch: enter the household code, your name and your role, once.
struct JoinView: View {
    @Environment(AppStore.self) private var store
    @State private var code = ""
    @State private var name = ""
    @State private var role: Role = .tracked
    @State private var isJoining = false
    @State private var problem: String?

    private var canJoin: Bool {
        !code.trimmingCharacters(in: .whitespaces).isEmpty
            && !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !isJoining
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Household code", text: $code)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    Text("Both phones use the same code.")
                }

                Section {
                    TextField("Your name", text: $name)
                        .textContentType(.givenName)
                    Picker("Role", selection: $role) {
                        ForEach(Role.allCases) { role in
                            Text(role.label).tag(role)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                if let problem {
                    Section {
                        Text(problem).foregroundStyle(.red)
                    }
                }

                Section {
                    Button {
                        join()
                    } label: {
                        HStack {
                            Text("Join")
                            if isJoining {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(!canJoin)
                }
            }
            .navigationTitle("Calorie Tool")
        }
    }

    private func join() {
        isJoining = true
        problem = nil
        Task {
            do {
                try await store.join(
                    code: code.trimmingCharacters(in: .whitespacesAndNewlines),
                    name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                    role: role
                )
            } catch {
                problem = error.localizedDescription
            }
            isJoining = false
        }
    }
}
