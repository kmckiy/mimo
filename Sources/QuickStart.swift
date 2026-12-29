import AppKit
import AVFoundation
import SwiftUI

enum SetupPage: Int, CaseIterable {
    case models, permissions, practice
    var heading:String {
        switch self {
        case .models: return "Выберите модель"
        case .permissions: return "Настройте доступ"
        case .practice: return "Попробуйте диктовку"
        }
    }
}

enum PracticeResult: Equatable {
    case empty, listening, processing, text(String), issue(String)
    var busy:Bool { self == .listening || self == .processing }
}

/// A transient guide on the menu bar. A practice take has a separate destination
/// and is cancelled (including both recognition children) if the popover closes.
final class QuickStart: NSObject, NSPopoverDelegate, ObservableObject {
    @Published var page:SetupPage = .models
    @Published var selected:SpeechModel = .tiny
    @Published var microphone:AVAuthorizationStatus = .notDetermined
    @Published var canPost = false
    @Published var limited = false
    @Published var automatic = true
    @Published var key = KeyBinding.defaultKey
    @Published var mode:PressMode = .hold
    @Published var language = "ru"
    @Published var practice: PracticeResult = .empty
    @Published var manageOnly = false
    @Published var verifierOnly = false
    weak var owner:AppController?
    private let popover = NSPopover()
    private var refresh:Timer?
    #if TESTING
    var simulatedAccess:(AVAuthorizationStatus,Bool,Bool)?
    #endif
    var visible:Bool { popover.isShown }
    var trying:Bool { visible && page == .practice }
    var usingPaste:Bool { automatic && (canPost || limited) }

    func show(_ app:AppController, page:SetupPage, selected:SpeechModel,
              manage:Bool = false, verifier:Bool = false) {
        guard let anchor = app.status.button, !visible else { return }
        owner = app
        self.manageOnly = manage
        self.verifierOnly = verifier
        self.selected = selected
        self.page = page
        self.practice = .empty
        self.key = app.binding
        self.mode = app.mode
        self.language = app.language
        updatePermissions()
        let content = NSHostingController(rootView:SetupView(guide:self,library:app.library))
        content.sizingOptions = []
        popover.contentViewController = content
        popover.contentSize = SetupView.size
        popover.behavior = .transient
        popover.delegate = self
        popover.animates = false
        NSApp.activate()
        popover.show(relativeTo:anchor.bounds,of:anchor,preferredEdge:.minY)
        if !visible { popover.contentViewController = nil; return }
        content.view.window?.makeKey()
        app.setupDidChange()
        refresh = Timer.scheduledTimer(withTimeInterval:0.8,repeats:true) { [weak self] _ in
            guard let self, self.page == .permissions else { return }
            self.updatePermissions()
        }
    }

    func updatePermissions() {
        #if TESTING
        let (mic,paste,someAccess) = simulatedAccess ?? (.notDetermined,false,false)
        #else
        let mic = AVCaptureDevice.authorizationStatus(for:.audio)
        let paste = Insertion.canPaste
        let someAccess = !paste && Insertion.permitted
        #endif
        if microphone != mic { microphone = mic }
        if canPost != paste { canPost = paste }
        if limited != someAccess { limited = someAccess }
        if let app = owner, automatic != app.automatic { automatic = app.automatic }
    }

    func requestingMicrophone(_ pending:Bool) {
        guard visible else { return }
        // Keep the guide open for the system microphone prompt, not while
        // navigating to the separate System Settings app.
        popover.behavior = pending ? .applicationDefined : .transient
    }

    func choose(_ candidate:SpeechModel) {
        if candidate != .parakeet { verifierOnly = false }
        selected = candidate
        owner?.library.clearIssue()
    }
    func advance() {
        guard let app = owner else { return }
        switch page {
        case .models:
            guard !app.library.busy else { return }
            if app.library.isLocal(selected) {
                if !verifierOnly { app.setModel(selected) }
                installed()
            } else {
                app.fetchModel(selected,keepSelection:verifierOnly)
            }
        case .permissions:
            updatePermissions()
            guard microphone == .authorized, app.library.isLocal(app.model) else { return }
            if !usingPaste { app.setAutomatic(false) }
            app.prepareForPractice()
            language = app.language
            move(.practice)
        case .practice:
            guard !practice.busy else { return }
            app.finishSetup()
            dismiss()
        }
    }
    func installed() {
        guard visible else { return }
        if manageOnly { dismiss() }
        else { move(.permissions) }
    }
    func move(_ step:SetupPage) {
        guard !practice.busy else { return }
        if step == .permissions { updatePermissions() }
        practice = .empty
        page = step
        owner?.setupDidChange()
    }
    func dismiss() { popover.performClose(nil) }
    func popoverWillClose(_ notification:Notification) {
        refresh?.invalidate(); refresh = nil
        owner?.setupWillClose()
        practice = .empty
    }
    func popoverDidClose(_ notification:Notification) {
        popover.contentViewController = nil
    }
}

struct SetupView: View {
    static let size = NSSize(width:392,height:466)
    @ObservedObject var guide: QuickStart
    @ObservedObject var library: ModelLibrary
    private var accent:Color { .accentColor }
    private var selected:SpeechModel { guide.selected }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:8) {
                Image(nsImage:Brand.tile(28)).accessibilityHidden(true)
                Text("mimo").font(.system(size:18,weight:.semibold,design:.rounded))
                Spacer()
                if !guide.manageOnly {
                    HStack(spacing:4) {
                        ForEach(SetupPage.allCases,id:\.rawValue) { step in
                            Capsule().fill(step.rawValue <= guide.page.rawValue ? accent : Color.secondary.opacity(0.18))
                                .frame(width:17,height:4)
                        }
                    }.accessibilityElement(children:.ignore)
                        .accessibilityLabel("Шаг \(guide.page.rawValue+1) из 3")
                }
                Button { guide.dismiss() } label: {
                    Image(systemName:"xmark.circle.fill").font(.system(size:17))
                        .symbolRenderingMode(.hierarchical).foregroundStyle(.secondary)
                }.buttonStyle(.plain).help("Закрыть").accessibilityLabel("Закрыть")
                    .padding(.leading,5)
            }
            .padding(.bottom,19)
            Text(guide.verifierOnly ? "Проверка коротких фраз" : guide.page.heading)
                .font(.system(size:23,weight:.bold)).tracking(-0.45).accessibilityAddTraits(.isHeader)
            Group {
                switch guide.page {
                case .models: models
                case .permissions: permissions
                case .practice: example
                }
            }
            Spacer(minLength:6)
            Divider()
            footer.padding(.top,13)
        }
        .padding(.horizontal,22).padding(.top,18).padding(.bottom,17)
        .frame(width:Self.size.width,height:Self.size.height,alignment:.topLeading)
    }

    private func detail(_ string:String) -> some View {
        Text(string).font(.system(size:13)).foregroundStyle(.secondary)
            .lineSpacing(1).fixedSize(horizontal:false,vertical:true)
            .frame(maxWidth:.infinity,alignment:.leading)
    }

    private var models:some View {
        VStack(alignment:.leading,spacing:0) {
            detail(guide.verifierOnly
                   ? "Parakeet проверит пустые ответы TinyASR. Выбранная модель останется прежней."
                   : "Скачайте только нужную модель. После этого диктовка работает без интернета.")
                .padding(.top,6).padding(.bottom,14)
            VStack(spacing:6) {
                ForEach([SpeechModel.tiny,.parakeet,.whisper],id:\.self) { model in
                    modelRow(model)
                }
            }
            .disabled(library.busy || !library.hasCatalog)
            .padding(.bottom,10)
            if let job = library.transfer {
                VStack(spacing:5) {
                    ProgressView(value:job.fraction).progressViewStyle(.linear)
                    HStack {
                        Text(job.stopping ? "Отмена…" : (job.isImport ? "Импорт" : "Загрузка") + " · " + job.model.name)
                        Spacer()
                        Text("\(Int(job.fraction*100)) %").monospacedDigit()
                    }.font(.system(size:12)).foregroundStyle(.secondary)
                }
            } else if let problem = library.problem {
                Text(problem.localizedDescription).font(.system(size:12)).foregroundStyle(.red)
                    .fixedSize(horizontal:false,vertical:true)
            } else if library.scanning {
                detail("Проверяем файлы на Mac…")
            } else {
                let info = selected == .tiny && !library.isLocal(.parakeet)
                    ? "Для диктовки достаточно TinyASR. Для проверки коротких фраз можно добавить Parakeet."
                    : "Сменить или удалить модель можно в меню mimo → Модель."
                Text(info).font(.system(size:12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal:false,vertical:true)
            }
        }
    }
    private func modelRow(_ model:SpeechModel) -> some View {
        let active = selected == model
        let present = library.isLocal(model)
        let size = library.size(model,onDisk:present)
        return Button { guide.choose(model) } label: {
            HStack(spacing:11) {
                Image(systemName:active ? "checkmark.circle.fill" : "circle")
                    .font(.system(size:17,weight:.medium))
                    .foregroundStyle(active ? accent : Color.secondary.opacity(0.5))
                    .accessibilityHidden(true)
                VStack(alignment:.leading,spacing:3) {
                    HStack {
                        Text(model.name).font(.system(size:14,weight:.semibold))
                        Spacer()
                        if present {
                            Label("На Mac",systemImage:"checkmark")
                                .font(.system(size:11,weight:.medium)).foregroundStyle(.secondary)
                        } else {
                            Text(size).monospacedDigit().font(.system(size:12)).foregroundStyle(.secondary)
                        }
                    }
                    Text(model.summary).font(.system(size:12)).foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.85)
                }
            }
            .padding(.horizontal,12).frame(height:57)
            .background(RoundedRectangle(cornerRadius:11).fill(active ? accent.opacity(0.085) : Color.primary.opacity(0.035)))
            .overlay(RoundedRectangle(cornerRadius:11).stroke(active ? accent.opacity(0.72) : Color.primary.opacity(0.08),lineWidth:1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.name + ", " + model.summary + ", " + (present ? "на Mac" : size))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var pasteHelp:String {
        if #available(macOS 27.3, *) {
            return "Для автовставки нажмите «Настроить», затем «+» → mimo. Можно выбрать отдельные приложения. Полный доступ даёт контроль над всем Mac."
        }
        return "Нажмите «Настроить» и включите mimo в «Универсальном доступе». Это разрешение даёт управление приложениями на Mac."
    }
    private var permissionHint:String {
        switch guide.microphone {
        case .denied:
            return "В «Конфиденциальности и безопасности» откройте «Микрофон» и включите mimo."
        case .restricted: return "Проверьте ограничения записи звука на этом Mac."
        default: return "Вернуться к настройке можно через значок mimo в строке меню."
        }
    }

    private var permissions:some View {
        VStack(alignment:.leading,spacing:0) {
            detail("Для диктовки нужен микрофон. Автовставку можно включить позже.").padding(.top,6).padding(.bottom,16)
            VStack(alignment:.leading,spacing:12) {
                accessRow("mic.fill","Микрофон",
                          guide.microphone == .restricted ? "Доступ ограничен macOS." : "Звук обрабатывается на Mac.",
                          allowed:guide.microphone == .authorized,
                          button:guide.microphone == .notDetermined ? "Разрешить" : "Настройки") {
                    if guide.microphone == .notDetermined { guide.requestingMicrophone(true) }
                    guide.owner?.allowMicrophone()
                }
                Divider().padding(.leading,39)
                accessRow("text.cursor","Автовставка",
                          guide.usingPaste ? (guide.canPost ? "В активное поле ввода." : "В разрешённых приложениях.") : "Без доступа нажимайте ⌘V.",
                          allowed:guide.usingPaste,
                          button:guide.canPost || guide.limited ? "Включить" : "Настроить") {
                    guide.owner?.enableSetupPaste()
                    guide.updatePermissions()
                }
            }
            .padding(13).background(RoundedRectangle(cornerRadius:13).fill(Color.primary.opacity(0.04)))
            .padding(.bottom,14)
            if guide.usingPaste {
                Button("Использовать только ⌘V") {
                    guide.owner?.setAutomatic(false)
                    guide.updatePermissions()
                }.buttonStyle(.link)
            } else {
                Text(pasteHelp)
                    .font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Text(permissionHint)
                .font(.system(size:12)).foregroundStyle(.secondary).padding(.top,10)
                .fixedSize(horizontal:false,vertical:true)
        }
    }
    private func accessRow(_ symbol:String,_ title:String,_ message:String,allowed:Bool,button:String,
                           action:@escaping ()->Void) -> some View {
        HStack(spacing:10) {
            Image(systemName:symbol).font(.system(size:19,weight:.medium))
                .foregroundStyle(allowed ? Color.green : accent).frame(width:28).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:3) {
                Text(title).font(.system(size:14,weight:.semibold))
                Text(message).font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:0)
            if allowed {
                Image(systemName:"checkmark.circle.fill").foregroundStyle(.green).font(.system(size:19))
                    .accessibilityLabel("Разрешено")
            } else {
                Button(button,action:action).controlSize(.regular).accessibilityLabel(button + " · " + title)
            }
        }.frame(minHeight:47)
    }

    private var example:some View {
        VStack(alignment:.leading,spacing:0) {
            detail("Пробная фраза появится только здесь. Она не попадёт в историю и буфер обмена.").padding(.top,6)
            VStack(spacing:12) {
                Text(guide.key.title)
                    .font(.system(size:20,weight:.semibold,design:.rounded)).lineLimit(1)
                    .minimumScaleFactor(0.8).padding(.horizontal,17).padding(.vertical,9)
                    .background(RoundedRectangle(cornerRadius:9).fill(Color(nsColor:.controlBackgroundColor))
                        .shadow(color:.black.opacity(0.12),radius:0.5,y:2))
                    .overlay(RoundedRectangle(cornerRadius:9).stroke(Color.primary.opacity(0.16)))
                Text(instruction).multilineTextAlignment(.center).font(.system(size:13)).lineSpacing(2)
                    .fixedSize(horizontal:false,vertical:true)
            }
            .frame(maxWidth:.infinity).padding(.vertical,17)
            HStack(spacing:11) {
                Image(systemName:practiceIcon).foregroundStyle(accent).font(.system(size:18))
                Text(practiceLabel).lineLimit(3).font(.system(size:14,weight:.medium))
                    .frame(maxWidth:.infinity,alignment:.leading)
            }.padding(.horizontal,14).frame(height:72)
                .background(RoundedRectangle(cornerRadius:12).fill(accent.opacity(0.08)))
            Text(guide.usingPaste ? "После настройки поставьте курсор в поле ввода. mimo вставит текст автоматически."
                 : "После настройки вставляйте распознанный текст в нужное поле с помощью ⌘V.")
                .font(.system(size:12)).foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true).padding(.top,12)
        }
    }
    private var instruction:String {
        switch guide.mode {
        case .hold,.hybrid:
            return "Зажмите клавишу и сделайте короткий вдох.\nСкажите " + examplePhrase + " и отпустите клавишу."
        case .toggle:
            return "Нажмите клавишу, сделайте короткий вдох,\nскажите " + examplePhrase + " и нажмите ещё раз."
        }
    }
    private var examplePhrase:String {
        switch guide.language {
        case "ru","auto": return "«Уже еду»"
        case "uk": return "«Вже їду»"
        case "en": return "«On my way»"
        default: return "пару слов"
        }
    }
    private var practiceIcon:String {
        switch guide.practice {
        case .empty: return "text.quote"
        case .listening: return "waveform"
        case .processing: return "ellipsis"
        case .text: return "checkmark.circle"
        case .issue: return "arrow.counterclockwise"
        }
    }
    private var practiceLabel:String {
        switch guide.practice {
        case .empty: return "Здесь появится текст"
        case .listening: return "Слушаю…"
        case .processing: return "Распознаю на Mac…"
        case .text(let value), .issue(let value): return value
        }
    }

    private var primaryTitle:String {
        switch guide.page {
        case .models:
            if library.isLocal(selected) { return guide.manageOnly ? "Выбрать" : "Далее" }
            if library.problem != nil { return "Повторить загрузку" }
            return "Скачать · " + library.size(selected)
        case .permissions: return guide.usingPaste ? "Далее" : "Продолжить с ⌘V"
        case .practice: return "Готово"
        }
    }

    private var footer:some View {
        HStack(spacing:10) {
            if guide.page == .models && !library.isLocal(selected) && !library.busy {
                Button("Импорт с диска…") { guide.owner?.importModel(selected,keepSelection:guide.verifierOnly) }
                    .buttonStyle(.link).help("Импортировать файлы из предыдущей версии mimo")
            } else if guide.page != .models {
                Button("Назад") { guide.move(guide.page == .practice ? .permissions : .models) }
                    .disabled(guide.practice.busy)
            } else {
                Button(library.transfer == nil ? "Позже" : "Свернуть") { guide.dismiss() }.buttonStyle(.link)
            }
            Spacer()
            if let job = library.transfer {
                Button("Отменить") { library.cancel() }.disabled(job.stopping)
            } else {
                Button(primaryTitle) { guide.advance() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(library.scanning || !library.hasCatalog || guide.practice.busy ||
                              (guide.page == .permissions && guide.microphone != .authorized))
            }
        }.controlSize(.large)
    }
}
