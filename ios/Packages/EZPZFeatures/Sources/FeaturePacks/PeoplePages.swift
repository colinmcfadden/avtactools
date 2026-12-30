import CoreDocuments
import CoreNetwork
import DesignSystem
import SwiftUI

/// New Mission Pack (Android's `NewPackContent`): a name, what it is for and who can open it. Once made it opens.
public struct NewPackForm: View {
    @Bindable var form: NewPack
    @FocusState private var naming: Bool
    @Environment(\.palette) private var palette
    public init(form: NewPack) { self.form = form }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("A shared space for one operation. Everyone in it edits the same LZ/PZs, routes and threats live.")
                        .foregroundStyle(palette.onSurfaceVariant)
                    if let words = form.error { Trouble(words: words) }
                }
                Section {
                    TextField("Name", text: Binding(get: { form.name }, set: { form.type(name: $0) }), prompt: Text("OP DK"))
                        .textInputAutocapitalization(.characters).autocorrectionDisabled().focused($naming).submitLabel(.done)
                    TextField(
                        "Description (optional)", text: Binding(get: { form.about }, set: { form.type(about: $0) }),
                        prompt: Text("What it is for (optional)"), axis: .vertical
                    )
                    .lineLimit(1...6)
                } header: {
                    Text("Pack")
                } footer: {
                    FieldFoot(error: form.nameError, hint: nil)
                }
                Section {
                    Picker("Who can open it", selection: Binding(get: { form.audience }, set: { form.choose($0) })) {
                        ForEach(NewPack.Audience.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if form.audience == .team {
                        Picker("Team", selection: $form.team) {
                            ForEach(form.teams) {
                                Text("\($0.name) · \(PackPanelWords.count($0.memberCount, "member"))").tag(Int?.some($0.id))
                            }
                        }
                        Picker("They can", selection: $form.teamRole) {
                            Text("Edit").tag("editor")
                            Text("View").tag("viewer")
                        }
                    }
                } header: {
                    Text("Who can open it")
                } footer: {
                    if form.audience == .justMe {
                        Text(
                            "Only you can open it. You can invite people later from Members.\(form.teamUnavailable.map { " \($0)" } ?? "")")
                    }
                }
                if form.audience != .justMe { people }
                Section {
                    Toggle("Start with items from my Library", isOn: $form.withLibrary)
                } footer: {
                    Text(
                        "Choose them after creating. Each goes in as a copy. While a pack is open, everything you create goes into it and its members can see it, threats included."
                    )
                }
            }
            .disabled(form.busy)
            .navigationTitle("New Mission Pack")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { form.close() }.disabled(form.busy) }
                ToolbarItem(placement: .confirmationAction) {
                    if form.busy { ProgressView() } else { Button("Create") { form.create() } }
                }
            }
        }
        .interactiveDismissDisabled(form.busy)
        .onChange(of: form.nameError) { _, words in if words != nil { naming = true } }
    }

    private var people: some View {
        Section {
            PersonField(search: form.search, type: { form.type(person: $0) }, pick: { form.pick($0) }, pickEmail: { form.pickEmail() })
            ForEach(form.invitees) { person in
                HStack {
                    Text(person.label).lineLimit(2)
                    Spacer()
                    Picker("Role of \(person.label)", selection: Binding(get: { person.role }, set: { form.role(person.id, $0) })) {
                        Text("Editor").tag("editor")
                        Text("Viewer").tag("viewer")
                    }
                    .labelsHidden()
                    Button("Remove \(person.label)", systemImage: "xmark.circle.fill") { form.remove(person.id) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(palette.onSurfaceVariant)
                }
            }
        } header: {
            Text("People")
        } footer: {
            FieldFoot(error: form.peopleError, hint: "Type a name or an email address. Names are found among your teammates.")
        }
    }
}

/// The person field and what it finds: teammates by name, or a whole address to invite.
struct PersonField: View {
    let search: PersonSearch
    let type: (String) -> Void
    let pick: (UserBrief) -> Void
    let pickEmail: (() -> Void)?
    var focused: FocusState<Bool>.Binding?
    @Environment(\.palette) private var palette

    init(
        search: PersonSearch, type: @escaping (String) -> Void, pick: @escaping (UserBrief) -> Void, pickEmail: (() -> Void)?,
        focused: FocusState<Bool>.Binding? = nil
    ) {
        self.search = search
        self.type = type
        self.pick = pick
        self.pickEmail = pickEmail
        self.focused = focused
    }

    var body: some View {
        HStack {
            let field = TextField("Name or email", text: Binding(get: { search.text }, set: { type($0) }))
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.emailAddress).textContentType(.none)
            if let focused { field.focused(focused) } else { field }
            if !search.text.isEmpty {
                Button("Clear the name", systemImage: "xmark.circle.fill") { type("") }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    .foregroundStyle(palette.onSurfaceVariant)
            }
        }
        ForEach(search.found) { person in
            Button {
                pick(person)
            } label: {
                HStack(spacing: 10) {
                    Face(person: PackPersonFacts(user: person.id, name: person.name, me: false))
                    VStack(alignment: .leading) {
                        Text(person.name).foregroundStyle(palette.onSurface)
                        Text(person.email).font(.caption).foregroundStyle(palette.onSurfaceVariant)
                    }
                }
            }
        }
        if let pickEmail, let email = search.email {
            Button(action: pickEmail) {
                Label {
                    VStack(alignment: .leading) {
                        Text("Invite \(email)")
                        Text("They get an email with a link to join").font(.caption).foregroundStyle(palette.onSurfaceVariant)
                    }
                } icon: {
                    Image(systemName: "envelope")
                }
            }
        }
    }
}

/// Members of the open pack (Android's `MembersContent`).
public struct MembersPage: View {
    @Bindable var model: PackMembers
    @FocusState private var typing: Bool
    @Environment(\.palette) private var palette
    public init(model: PackMembers) { self.model = model }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(MembersWords.intro).foregroundStyle(palette.onSurfaceVariant)
                    if let words = model.loadError { Trouble(words: words) { model.load() } }
                    if model.people == nil, model.loadError == nil { ProgressView() }
                }
                if let people = model.people {
                    if people.owner { invite }
                    if people.owner { share(people) }
                    Section("Members · \(people.members.count)") { ForEach(people.members) { row($0, people) } }
                    if people.owner { pending(people) }
                    Section {
                    } footer: {
                        Text(MembersWords.note)
                    }
                }
            }
            .disabled(model.busy)
            .navigationTitle("Members of \(model.pack)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { model.close() } }
                if model.busy { ToolbarItem(placement: .topBarLeading) { ProgressView() } }
            }
            .alert(
                question?.title ?? "", isPresented: Binding(get: { model.question != nil }, set: { if !$0 { model.dismissQuestion() } })
            ) {
                Button(question?.action ?? "", role: .destructive) { model.confirm() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(question?.text ?? "")
            }
        }
        .onAppear { if model.inviting { typing = true } }
    }

    private var question: (title: String, text: String, action: String)? {
        switch model.question {
        case .handOver(let member):
            (
                "Make \(MembersWords.label(member)) the owner of \(model.pack)?",
                "A pack has one owner. You become an editor: you can still change what is in it, but only they can manage members, finish, reopen or delete it, or hand it back to you.",
                "Make owner"
            )
        case .remove(let member):
            (
                "Take \(MembersWords.label(member)) off \(model.pack)?",
                "They can no longer open it. What they added stays in the pack.", "Take off"
            )
        case .revoke(let invite):
            (
                "Withdraw the invitation to \(invite.email ?? "")?",
                "The link in their email stops working. You can invite them again.", "Withdraw"
            )
        case .stopSharing(let team):
            (
                "Stop sharing \(model.pack) with \(team.name)?",
                "Its members can no longer open it, unless they are in it by name. You can share it again.", "Stop sharing"
            )
        case nil: nil
        }
    }

    private var invite: some View {
        Section {
            PersonField(
                search: model.search, type: { model.type(person: $0) }, pick: { model.pick($0) }, pickEmail: nil, focused: $typing)
            Picker("As", selection: $model.role) {
                Text("Editor").tag("editor")
                Text("Viewer").tag("viewer")
            }
            Button("Invite", systemImage: "person.badge.plus") {
                typing = false
                model.invite()
            }
            .disabled(model.chosen == nil && model.search.text.isEmpty)
        } header: {
            Text("Invite")
        } footer: {
            FieldFoot(error: model.inviteError, hint: model.inviteHint)
        }
    }

    @ViewBuilder private func share(_ people: PackPeople) -> some View {
        if let shared = people.shared {
            Section("Shared with this team") {
                LabeledContent("Team", value: shared.name)
                Picker("They can", selection: Binding(get: { shared.role }, set: { model.sharedRole($0) })) {
                    Text("Edit").tag("editor")
                    Text("View").tag("viewer")
                }
                Button("Stop sharing", role: .destructive) { model.ask(.stopSharing(shared)) }
            }
        }
        if !model.shareable.isEmpty {
            Section(people.shared == nil ? "Share with a team" : "Share with another team instead") {
                Picker("Team", selection: Binding(get: { model.shareTeam?.id }, set: { model.shareTo = $0 })) {
                    ForEach(model.shareable) {
                        Text("\($0.name) · \(PackPanelWords.count($0.memberCount, "member"))").tag(Int?.some($0.id))
                    }
                }
                Picker("They can", selection: $model.shareRole) {
                    Text("Edit").tag("editor")
                    Text("View").tag("viewer")
                }
                Button("Share with team", systemImage: "person.3") { model.share() }
            }
        }
    }

    private func row(_ member: PackMember, _ people: PackPeople) -> some View {
        let name = MembersWords.label(member)
        let me = member.userId == model.me
        return HStack(spacing: 10) {
            Face(person: PackPersonFacts(user: member.userId, name: name, me: me, here: model.here.contains(member.userId)))
            VStack(alignment: .leading, spacing: 1) {
                Text(me ? "\(name) (you)" : name).lineLimit(2)
                Text(member.email).font(.caption).foregroundStyle(palette.onSurfaceVariant).lineLimit(1)
                if let seen = MembersWords.seen(member, here: model.here, me: model.me) {
                    Text(seen).font(.caption).foregroundStyle(seen == "Here now" ? palette.success : palette.onSurfaceVariant)
                }
            }
            Spacer(minLength: 4)
            if people.owner, member.role != "owner" {
                Menu {
                    Picker(
                        "Role",
                        selection: Binding(
                            get: { member.role }, set: { if $0 == "owner" { model.ask(.handOver(member)) } else { model.role(member, $0) } }
                        )
                    ) {
                        Text("Editor").tag("editor")
                        Text("Viewer").tag("viewer")
                        Text("Owner").tag("owner")
                    }
                    Divider()
                    Button("Take off the pack…", systemImage: "person.badge.minus", role: .destructive) { model.ask(.remove(member)) }
                } label: {
                    HStack(spacing: 4) {
                        Text(PackWords.role(member.role))
                        Image(systemName: "chevron.up.chevron.down").font(.caption2)
                    }
                    .frame(minHeight: Metrics.touchTarget)
                }
                .accessibilityLabel("\(PackWords.role(member.role)), role for \(name). Change role")
            } else {
                Text(PackWords.role(member.role)).foregroundStyle(palette.onSurfaceVariant)
            }
        }
    }

    @ViewBuilder private func pending(_ people: PackPeople) -> some View {
        if let waiting = people.pending {
            if !waiting.isEmpty {
                Section("Pending · \(waiting.count)") {
                    ForEach(waiting) { invite in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(invite.email ?? "")
                            Text(MembersWords.pending(invite)).font(.caption).foregroundStyle(palette.onSurfaceVariant)
                            HStack {
                                Button("Resend") { model.resend(invite) }
                                    .accessibilityLabel("Resend the invitation to \(invite.email ?? "")")
                                Button("Revoke", role: .destructive) { model.ask(.revoke(invite)) }
                                    .accessibilityLabel("Revoke the invitation to \(invite.email ?? "")")
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
        } else {
            Section("Pending") { Trouble(words: "The invitations waiting could not be loaded.") { model.load() } }
        }
    }
}

/// The person's teams (Android's `TeamsContent`): the list, and a team's page with its members and invitations.
public struct TeamsPage: View {
    @Bindable var model: PackTeams
    @Environment(\.palette) private var palette
    public init(model: PackTeams) { self.model = model }

    public var body: some View {
        NavigationStack(path: Binding(get: { model.chosen.map { [$0] } ?? [] }, set: { if $0.isEmpty { model.choose(nil) } })) {
            Form {
                Section {
                    Text(TeamsWords.intro).foregroundStyle(palette.onSurfaceVariant)
                    if let words = model.listError { Trouble(words: words) { model.loadList() } }
                    if !model.loaded, model.listError == nil { ProgressView() }
                }
                Section("Your teams") {
                    if model.loaded, model.teams.isEmpty { Text(TeamsWords.empty).foregroundStyle(palette.onSurfaceVariant) }
                    ForEach(model.teams) { team in
                        Button {
                            model.choose(team.id)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(team.name).foregroundStyle(palette.onSurface)
                                    Text(TeamsWords.meta(team)).font(.caption).foregroundStyle(palette.onSurfaceVariant)
                                }
                                Spacer()
                                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(
                                    palette.onSurfaceVariant)
                            }
                            .contentShape(Rectangle())
                        }
                    }
                    Button("New team", systemImage: "plus") { model.newTeam() }
                }
            }
            .navigationTitle("Teams")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.close() } } }
            .navigationDestination(for: Int.self) { _ in TeamDetail(model: model) }
        }
        .sheet(isPresented: Binding(get: { model.naming != nil }, set: { if !$0 { model.dismissName() } })) {
            TeamNameForm(model: model).environment(\.palette, palette).presentationDetents([.medium])
        }
    }
}

private struct TeamDetail: View {
    @Bindable var model: PackTeams
    @Environment(\.palette) private var palette

    var body: some View {
        Form {
            if let words = model.teamError { Section { Trouble(words: words) { model.loadTeam() } } }
            if let page = model.shown {
                Section { Text(TeamsWords.meta(page.team)).foregroundStyle(palette.onSurfaceVariant) }
                if model.manager { invite }
                Section("Members · \(page.team.members.count)") { ForEach(page.team.members) { row($0) } }
                if model.manager { pending(page) }
                Section {
                    if model.owner {
                        Button("Delete team", role: .destructive) { model.ask(.delete) }
                    } else {
                        Button("Leave team", role: .destructive) { model.ask(.leave) }
                    }
                }
            } else if model.teamError == nil {
                Section { ProgressView() }
            }
        }
        .disabled(model.busy)
        .navigationTitle(model.chosenName)
        .toolbar {
            if model.manager {
                ToolbarItem(placement: .primaryAction) { Button("Rename", systemImage: "pencil") { model.rename() }.disabled(model.busy) }
            }
        }
        .alert(question?.title ?? "", isPresented: Binding(get: { model.question != nil }, set: { if !$0 { model.dismissQuestion() } })) {
            Button(question?.action ?? "", role: .destructive) { model.confirm() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(question?.text ?? "")
        }
    }

    private var question: (title: String, text: String, action: String)? {
        let team = model.chosenName
        return switch model.question {
        case .handOver(let member):
            (
                "Make \(TeamsWords.label(member)) the owner of \(team)?",
                "A team has one owner. You become an admin: you can still invite and remove members, but not delete the team or change roles.",
                "Make owner"
            )
        case .remove(let member):
            (
                "Remove \(TeamsWords.label(member)) from \(team)?",
                "They stay in any pack they were added to by name; packs shared with the team stop opening for them.", "Remove"
            )
        case .revoke(let invite):
            (
                "Withdraw the invitation to \(invite.email ?? "")?",
                "The link in their email stops working. You can invite them again.", "Withdraw"
            )
        case .leave:
            (
                "Leave \(team)?",
                "Packs shared with the team stop opening for you, unless you were added to them by name. Someone in the team can invite you back.",
                "Leave"
            )
        case .delete:
            (
                "Delete \(team)?",
                "It goes for all \(model.shown?.team.members.count ?? 0) members. Packs shared with it are not deleted, but stop opening for anyone who was only in them through the team.",
                "Delete team"
            )
        case nil: nil
        }
    }

    private var invite: some View {
        Section {
            TextField("Email", text: $model.email, prompt: Text("name@army.mil")).keyboardType(.emailAddress)
                .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.send).onSubmit { model.invite() }
            if model.owner {
                Picker("As", selection: $model.inviteRole) {
                    Text("Member").tag("member")
                    Text("Admin").tag("admin")
                }
            }
            Button("Invite", systemImage: "paperplane") { model.invite() }
        } header: {
            Text("Invite by email")
        } footer: {
            FieldFoot(error: model.emailError, hint: TeamsWords.inviteHint)
        }
    }

    private func row(_ member: TeamMember) -> some View {
        let name = TeamsWords.label(member)
        let me = member.userId == model.me
        return HStack(spacing: 10) {
            Face(person: PackPersonFacts(user: member.userId, name: name, me: me))
            VStack(alignment: .leading, spacing: 1) {
                Text(me ? "\(name) (you)" : name).lineLimit(2)
                Text(member.email).font(.caption).foregroundStyle(palette.onSurfaceVariant).lineLimit(1)
                Text(TeamsWords.joined(member)).font(.caption).foregroundStyle(palette.onSurfaceVariant)
            }
            Spacer(minLength: 4)
            let changeable = model.owner && !me && member.role != "owner"
            if changeable || model.removable(member) {
                Menu {
                    if changeable {
                        Picker(
                            "Role",
                            selection: Binding(
                                get: { member.role },
                                set: { if $0 == "owner" { model.ask(.handOver(member)) } else { model.role(member, $0) } })
                        ) {
                            Text("Member").tag("member")
                            Text("Admin").tag("admin")
                            Text("Owner").tag("owner")
                        }
                    }
                    if model.removable(member) {
                        Button("Remove from the team…", systemImage: "person.badge.minus", role: .destructive) {
                            model.ask(.remove(member))
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(TeamsWords.role(member.role))
                        Image(systemName: "chevron.up.chevron.down").font(.caption2)
                    }
                    .frame(minHeight: Metrics.touchTarget)
                }
                .accessibilityLabel("\(TeamsWords.role(member.role)), \(name). Change")
            } else {
                Text(TeamsWords.role(member.role)).foregroundStyle(palette.onSurfaceVariant)
            }
        }
    }

    @ViewBuilder private func pending(_ page: TeamPage) -> some View {
        if let invites = page.invites {
            if !invites.isEmpty {
                Section("Pending · \(invites.count)") {
                    ForEach(invites) { invite in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(invite.email ?? "")
                                Text(MembersWords.pending(invite)).font(.caption).foregroundStyle(palette.onSurfaceVariant)
                            }
                            Spacer()
                            Button("Revoke", role: .destructive) { model.ask(.revoke(invite)) }.buttonStyle(.bordered)
                                .accessibilityLabel("Revoke the invitation to \(invite.email ?? "")")
                        }
                    }
                }
            }
        } else {
            Section("Pending") { Trouble(words: "The invitations waiting could not be loaded.") { model.loadTeam() } }
        }
    }
}

private struct TeamNameForm: View {
    let model: PackTeams
    @FocusState private var typing: Bool

    var body: some View {
        let renaming = model.naming?.team != nil
        NavigationStack {
            Form {
                Section {
                    TextField(
                        "Team name", text: Binding(get: { model.naming?.name ?? "" }, set: { model.name($0) }),
                        prompt: Text("B Co 2-10 AVN")
                    )
                    .focused($typing).submitLabel(.done).onSubmit { model.submitName() }
                } footer: {
                    FieldFoot(
                        error: model.naming?.error,
                        hint: renaming
                            ? "Everyone in the team sees the new name."
                            : "A unit or section people will recognise. You will be its owner; invite people once it is made.")
                }
            }
            .disabled(model.busy)
            .navigationTitle(renaming ? "Rename the team" : "New team")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.dismissName() }.disabled(model.busy) }
                ToolbarItem(placement: .confirmationAction) {
                    if model.busy { ProgressView() } else { Button(renaming ? "Rename" : "Create") { model.submitName() } }
                }
            }
        }
        .interactiveDismissDisabled(model.busy)
        .onAppear { typing = true }
    }
}
