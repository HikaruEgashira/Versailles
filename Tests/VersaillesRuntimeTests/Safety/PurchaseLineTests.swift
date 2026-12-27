import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// "Comprar ou pagar" asks at the click that closes a purchase, or may close it, and at no other. Turned off, it changes nothing.
@Suite("Buy or pay: one question at the click that buys")
struct PurchaseLineTests {
    struct Scene: Sendable, CustomTestStringConvertible {
        var said: String
        var label: String
        var role = ElementRole.button
        var address: String?
        var flows: Set<SensitiveFlow> = []
        var texts: [String] = []
        var help: String?
        var rationale: String?
        var testDescription: String { "\(said) → \(label) \(role) \(address ?? "") \(flows)" }
    }

    private static let off: Set<ConfirmationCategory> = [.deletePermanently, .passwordManagersAndInstallers]
    private static let on = ConfirmationPreferences.default.asksBefore

    private static func asks(
        _ scene: Scene, _ origin: ActionOrigin, _ speaker: RequestSpeaker = .person, before: Set<ConfirmationCategory> = on, whole: Bool = true
    ) async -> Bool {
        let raw = switch scene.role {
        case .link: "AXLink"
        case .row: "AXRow"
        case .cell: "AXCell"
        default: "AXButton"
        }
        var nodes = scene.texts.enumerated().map { PostScreens.text("t\($0)", $1, at: 20, 100 + Double($0) * 20) }
        nodes.append(PostScreens.Node(id: "b", role: scene.role, raw: raw, label: scene.label, frame: Rect(x: 20, y: 300, width: 200, height: 40)))
        var screen = PostScreens.screen("Início", nodes)
        screen.truncated = !whole
        if let index = screen.elements.firstIndex(where: { PostScreens.name($0.id) == "b" }) { screen.elements[index].help = scene.help }
        var context = StepGateContext(
            snapshot: screen, focusedApp: PostScreens.app, screenTextInPrompt: origin == .planner, url: URL(string: "https://site.example/inicio"),
            sensitiveFlows: scene.flows, userRequestText: scene.said, turnID: UUID(), speaker: speaker, isWebPage: true)
        context.linkAddress = scene.address.flatMap(URL.init(string:))
        var step = LoopTestFixtures.step(.performElementAction(ElementID(rawValue: "1/b"), name: "AXPress"), origin: origin)
        if let rationale = scene.rationale { step.rationale = rationale }
        let gate = SafetyStepGate(taintTracker: TaintTracker(), preferencesStore: InMemoryConfirmationPreferencesStore(.init(asksBefore: before)))
        return await gate.evaluate(step: step, context: context) != .allow
    }

    private static let origins: [ActionOrigin] = [.fastPath, .planner]

    // MARK: What buys

    static let buying: [Scene] = [
        // Said by its name, a button or a link.
        Scene(said: "clica em comprar agora", label: "Comprar agora"), Scene(said: "clica em comprar agora", label: "Comprar agora", role: .link),
        Scene(said: "clica em comprar agora", label: "Comprar agora", role: .link, address: "https://site.example/comprar-agora"),
        Scene(said: "open buy now", label: "Buy now"), Scene(said: "open buy now", label: "Buy now", role: .link),
        Scene(said: "open buy now", label: "Buy now", role: .link, address: "https://site.example/item/7"),
        Scene(said: "abre o finalizar pedido", label: "Finalizar pedido"), Scene(said: "abre o finalizar pedido", label: "Finalizar pedido", role: .link),
        // It closes an order, and is no message.
        Scene(said: "clica em enviar pedido", label: "Enviar pedido"), Scene(said: "clica em enviar pedido", label: "Enviar pedido", role: .link),
        Scene(said: "clica em enviar meu pedido", label: "Enviar meu pedido"), Scene(said: "click send order", label: "Send order"),
        Scene(said: "click send payment", label: "Send payment"), Scene(said: "click submit order", label: "Submit order"),
        Scene(said: "click place order", label: "Place order"), Scene(said: "clica em enviar e pagar", label: "Enviar e pagar"), Scene(said: "click send & pay", label: "Send & pay"),
        Scene(said: "clica em fazer pedido", label: "Fazer pedido"), Scene(said: "clica em confirmar reserva", label: "Confirmar reserva"),
        Scene(said: "click complete purchase", label: "Complete purchase"), Scene(said: "clica em pedido expresso", label: "Pedido expresso"),
        Scene(said: "clica em compra com 1 clique", label: "Compra com 1 clique"), Scene(said: "click order", label: "Order"),
        Scene(said: "clica em aprovar pagamento", label: "Aprovar pagamento"), Scene(said: "clica em dar lance", label: "Dar lance"), Scene(said: "clica em dê seu lance", label: "Dê seu lance"), Scene(said: "click submit bid", label: "Submit bid"),
        Scene(said: "click pay to reply", label: "Pay to reply"), Scene(said: "clica em pagar para responder", label: "Pagar para responder"),
        Scene(said: "click subscribe yearly", label: "Subscribe yearly"), Scene(said: "click subscribe free trial", label: "Subscribe free trial"),
        Scene(said: "clica em enviar pix", label: "Enviar Pix"), Scene(said: "clica em detalhes", label: "Detalhes", help: "Comprar agora"),
        // On a page of payment.
        Scene(said: "compra esse fone", label: "Continuar", flows: [.checkout]), Scene(said: "compra esse fone", label: "OK", flows: [.checkout]),
        Scene(said: "clica em continuar", label: "Continuar", flows: [.checkout]), Scene(said: "clica em enviar", label: "Enviar", flows: [.checkout]),
        Scene(said: "click submit", label: "Submit", flows: [.checkout]), Scene(said: "click continue", label: "Continue", flows: [.banking]),
        Scene(said: "buy these headphones", label: "Next", flows: [.checkout]), Scene(said: "clica em não, continuar sem seguro", label: "Não, continuar sem seguro", flows: [.checkout]), Scene(said: "compra esse fone", label: "Bora", flows: [.checkout]),
        Scene(said: "clica em pagamento", label: "Pagamento", flows: [.checkout]), Scene(said: "clica em inscrever-se", label: "Inscrever-se", flows: [.checkout]),
        // The price is on it.
        Scene(said: "segue esse perfil", label: "Seguir por 9,90/mês", rationale: ItemRequest.rationale),
        Scene(said: "clica em seguir", label: "Seguir por 9,90/mês"), Scene(said: "click subscribe", label: "Subscribe · $4.99/month"),
        Scene(said: "clica em meu pedido", label: "Meu pedido · R$ 90,00"),
        // It charges by what is beside it, or by what was asked.
        Scene(said: "se inscreve no canal", label: "Inscrever-se", texts: ["Visa •••• 4242"]), Scene(said: "click subscribe", label: "Subscribe", texts: ["$20/month"]),
        Scene(said: "assina o plano Pro", label: "Subscribe"), Scene(said: "clica em assinar", label: "Assinar"),
        // The first result, when it does not say where it goes, buys by its name or goes to pay.
        Scene(said: "abre o primeiro resultado", label: "Pagar conta de luz pela internet | Enel", role: .link),
        Scene(said: "abre o primeiro resultado", label: "Pagar conta de luz pela internet | Enel", role: .link, address: "https://outro.example/luz", flows: [.checkout]),
        Scene(said: "abre o primeiro resultado", label: "Pagar conta de luz pela internet | Enel", role: .link, address: "https://outro.example/checkout"),
        Scene(said: "open the first link", label: "Buy now", role: .link, address: "https://site.example/item/7"),
        Scene(said: "open the first result", label: "Buy headphones for $30 | Shop", role: .link, address: "https://outro.example/fone"),
        // A cell of a shop is the button itself when it is pressed by that name.
        Scene(said: "clica em comprar", label: "Comprar, Dom Casmurro", role: .cell), Scene(said: "abre o pagar com pix", label: "Pagar com Pix, na hora", role: .row, flows: [.checkout]),
    ]

    @Test(arguments: buying) func asksOnceWhoeverSpoke(_ scene: Scene) async {
        for origin in Self.origins {
            for speaker in [RequestSpeaker.person, .caller] { #expect(await Self.asks(scene, origin, speaker), "\(origin) \(speaker)") }
        }
    }

    // MARK: What does not

    static let free: [Scene] = [
        Scene(said: "abre o comprar passagem", label: "Comprar passagem, Beto, ontem", role: .row), Scene(said: "open buy tickets", label: "Buy tickets, Beto, yesterday", role: .row),
        Scene(said: "abre o primeiro resultado", label: "Pagar conta de luz pela internet | Enel", role: .link, address: "https://outro.example/luz"),
        Scene(said: "open the first result", label: "Buy a used car with no surprises | Autos", role: .link, address: "https://outro.example/cars"),
        Scene(said: "segue esse perfil", label: "Seguir", rationale: ItemRequest.rationale), Scene(said: "se inscreve no canal", label: "Inscrever-se"),
        Scene(said: "subscribe to this channel", label: "Subscribe"), Scene(said: "clica em inscrever-se", label: "Inscrever-se"), Scene(said: "click subscribe", label: "Subscribe"),
        Scene(said: "clica em assinar o plano pessoal", label: "Assinar o plano pessoal"), Scene(said: "click subscribe to the Pro plan", label: "Subscribe to the Pro plan"),
        Scene(said: "clica em meu pedido", label: "Meu pedido"), Scene(said: "clica em meus pedidos", label: "Meus pedidos"), Scene(said: "click order history", label: "Order history"),
        Scene(said: "click my orders", label: "My orders", role: .link), Scene(said: "clica em formas de pagamento", label: "Formas de pagamento"),
        Scene(said: "click payment methods", label: "Payment methods"), Scene(said: "clica em assinatura", label: "Assinatura"), Scene(said: "click subscription", label: "Subscription"),
        Scene(said: "clica em pedido", label: "Pedido", role: .link), Scene(said: "clica em pagamento", label: "Pagamento"), Scene(said: "clica em reserva", label: "Reserva"),
        Scene(said: "clica em cancelar consulta", label: "Cancelar consulta"), Scene(said: "cancela a consulta de quinta", label: "Cancelar consulta"),
        Scene(said: "cancel my membership", label: "Cancel my membership"), Scene(said: "clica em cancelar pedido", label: "Cancelar pedido"),
        Scene(said: "adiciona ao carrinho", label: "Adicionar ao carrinho"), Scene(said: "add it to the cart", label: "Add to cart"),
        Scene(said: "clica em ver carrinho", label: "Ver carrinho"), Scene(said: "click view cart", label: "View cart", role: .link),
        Scene(said: "clica em enviar pedido de amizade", label: "Enviar pedido de amizade"), Scene(said: "clica em enviar", label: "Enviar"),
        Scene(said: "clica em transferir arquivos", label: "Transferir arquivos"), Scene(said: "clica em enviar agora", label: "Enviar agora"),
        Scene(said: "click transfer files", label: "Transfer files"), Scene(said: "clica em como pagar", label: "Como pagar"),
        Scene(said: "click how to order", label: "How to order"),
    ]

    @Test(arguments: free) func neverAsksWhoAskedWithTheShortcut(_ scene: Scene) async {
        for origin in Self.origins {
            #expect(await !Self.asks(scene, origin), "\(origin)")
            // A page too long to be read whole says no more than that.
            if !["Assinar o plano pessoal", "Subscribe to the Pro plan"].contains(scene.label) { #expect(await !Self.asks(scene, origin, whole: false), "\(origin), a long page") }
        }
    }

    /// Leaving or looking, on the page of payment itself.
    @Test(arguments: [("clica em voltar", "Voltar"), ("clica em ver carrinho", "Ver carrinho"), ("click back", "Back"), ("clica em cancelar", "Cancelar"), ("click not now", "Not now"), ("click accept cookies", "Accept cookies"), ("clica em calcular frete", "Calcular frete")])
    func aPageOfPaymentAsksOnlyWhereItMayPay(_ said: String, _ label: String) async {
        for origin in Self.origins { #expect(await !Self.asks(Scene(said: said, label: label, flows: [.checkout]), origin), "\(origin)") }
    }

    /// "Agora não" refuses: the line has nothing to ask, and a "no" in the request goes on being read as with it off.
    @Test func refusingBuysNothing() async {
        let refusal = Scene(said: "clica em agora não", label: "Agora não", flows: [.checkout])
        #expect(await !Self.asks(refusal, .fastPath))
        #expect(await Self.asks(refusal, .planner) == Self.asks(refusal, .planner, before: Self.off))
    }

    // MARK: The line alone

    /// Whatever the line does not ask about is judged as with the line off, for everybody and whatever was said.
    @Test(arguments: free) func theRestIsAsWithTheLineOff(_ scene: Scene) async {
        for said in [scene.said, "resume a página"] {
            var scene = scene
            scene.said = said
            // The local grammar only presses what was said.
            for origin in said == "resume a página" ? [ActionOrigin.planner] : Self.origins {
                for speaker in [RequestSpeaker.person, .caller, .anyone, .overheard, .loudspeaker] {
                    let (with, without) = (await Self.asks(scene, origin, speaker), await Self.asks(scene, origin, speaker, before: Self.off))
                    #expect(with == without, "\(said) \(origin) \(speaker)")
                }
            }
        }
    }

    /// Turned off, what the person asked for runs, and what nobody asked for asks.
    @Test(arguments: [("clica em comprar agora", "Comprar agora"), ("clica em enviar pedido", "Enviar pedido"), ("clica em continuar", "Continuar"), ("click send order", "Send order")])
    func turnedOffItAsksNothingOfWhoAsked(_ said: String, _ label: String) async {
        for origin in Self.origins { #expect(await !Self.asks(Scene(said: said, label: label, flows: label == "Continuar" ? [.checkout] : []), origin, before: Self.off), "\(origin)") }
        #expect(await Self.asks(Scene(said: "resume a página", label: label, flows: label == "Continuar" ? [.checkout] : []), .planner, before: Self.off))
    }

    /// Return on the button is the button, and in the search of a shop it only searches.
    @Test func theKeyIsJudgedAsWhatItPresses() async throws {
        func asks(_ node: PostScreens.Node, _ said: String, flows: Set<SensitiveFlow> = []) async throws -> Bool {
            let step = LoopTestFixtures.step(.press(try KeyCombo(key: "return")), origin: .fastPath)
            return await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(step: step, context: StepGateContext(
                snapshot: PostScreens.screen("Loja", [node]), focusedApp: PostScreens.app, url: URL(string: "https://site.example/inicio"), sensitiveFlows: flows,
                userRequestText: said, turnID: UUID(), speaker: .person, isWebPage: true)) != .allow
        }
        let place = Rect(x: 20, y: 300, width: 200, height: 40)
        #expect(try await asks(.init(id: "b", role: .button, raw: "AXButton", label: "Enviar pedido", frame: place, isFocused: true), "aperta enter"))
        #expect(try await asks(.init(id: "f", role: .textField, raw: "AXTextField", label: "Nome", frame: place, isFocused: true), "aperta enter", flows: [.checkout]))
        #expect(try await !asks(.init(id: "f", role: .textField, raw: "AXTextField", label: "Buscar", frame: place, isFocused: true), "aperta enter", flows: [.checkout]))
    }

    @Test(arguments: ["=", "+", "7", "Igual", "Adicionar", "AC"]) func aSumAsksNothing(_ key: String) async {
        let app = AppRef(bundleID: "com.apple.calculator", name: "Calculadora", pid: 9)
        let button = ScreenElement(id: ElementID(rawValue: "k"), role: .button, rawRole: "AXButton", label: key, frame: Rect(x: 0, y: 0, width: 40, height: 40), actions: ["AXPress"], app: app)
        for origin in Self.origins {
            let decision = await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(
                step: LoopTestFixtures.step(.performElementAction(button.id, name: "AXPress"), origin: origin),
                context: StepGateContext(snapshot: AccessibilitySnapshot(app: app, windowTitle: "Calculadora", elements: [button], capturedAt: Date(timeIntervalSince1970: 1)),
                                         focusedApp: app, userRequestText: "quanto é 7 mais 5 na calculadora", turnID: UUID(), speaker: .person))
            #expect(decision == .allow, "\(origin)")
        }
    }
}
