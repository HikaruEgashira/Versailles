import Foundation

/// The click that closes a purchase, or that may close it: the only one "Comprar ou pagar" asks about (product decision, 26/12/2026).
///
/// `RiskClassifier` calls "payment" whatever speaks of money, and that keeps deciding what nobody asked for. This one is about what the
/// person did ask for: to follow somebody, to look at an order or to cancel an appointment buys nothing.
enum PurchaseClick {
    static func mayClose(_ step: ActionStep, reasons: [SafetyReason], context: SafetyContext, requestText: String?) -> Bool {
        let target = context.target, own = Set(reasons), takesMoney = !own.isDisjoint(with: [.payment, .purchase])
        guard ConfirmationCategoryPolicy.isClickLike(step.action) else {
            // Return in the search of a shop looks for something.
            return takesMoney && !SafetyTextAnalysis.isSearchField(target.element)
        }
        if DialogPurpose.of(step.action, target: target) == .pay { return true }
        guard let element = target.element else { return takesMoney || own.contains(.sensitiveFlow) && isWherePaid(target) }
        let texts = texts(of: element), intent = RequestIntent(requestText)
        guard !givesUp(texts) else { return false }
        if isWherePaid(target) {
            return !own.isDisjoint(with: [.payment, .purchase, .send, .submit, .grantOrApprove, .sensitiveFlow]) && mayGoOn(element, texts: texts, intent: intent)
        }
        guard takesMoney || !own.isDisjoint(with: [.send, .submit]) && texts.contains(where: { closesAnOrder($0) || !spending.isDisjoint(with: $0) }) else { return false }
        if PaidFollow.price(on: element) != nil || SafetyTextAnalysis.namesAnAmount(element) { return true }
        return !isFree(step, element, reasons: reasons, context: context, intent: intent, requestText: requestText)
            && !(texts.contains { speaksOfAnOrder($0) || movesFiles($0) || tellsHow($0) } && !texts.contains(where: buys))
    }

    /// What charges nothing, whatever verb it has: following somebody, the page of a plan, an item of a list, the page of a result.
    private static func isFree(
        _ step: ActionStep, _ element: ScreenElement, reasons: [SafetyReason], context: SafetyContext, intent: RequestIntent, requestText: String?
    ) -> Bool {
        let target = context.target
        // "Assinar" alone also ends a payment: it follows somebody only for whoever asked for that.
        if !PaidFollow.pays(target), !target.showsAPayment, !intent.asksToPay, !texts(of: element).contains(where: { $0.last.map(byTime.contains) == true }), ActionVerbs.opens(element, with: .follow) || intent.acts.contains(.pay) { return true }
        // Text of the screen is in every request that went to the model.
        if SubscriptionButton.onlyOpensThePlan(step, reasons: reasons.filter { $0 != .contaminatedSession }, context: context, requestText: requestText) { return true }
        if element.role == .link { return target.leadsToAnotherPage && intent.asksToOpenAResult && !ItemName.isUrgent(element) }
        return ItemName.isAnItem(element, onAPage: target.isWebPage, in: intent)
    }

    private static func isWherePaid(_ target: TargetContext) -> Bool { !target.sensitiveFlows.isDisjoint(with: [.checkout, .banking]) }

    /// Whether a click where one pays may end it: a name that goes on or says nothing, or any other for whoever asked to buy.
    private static func mayGoOn(_ element: ScreenElement, texts: [[String]], intent: RequestIntent) -> Bool {
        if texts.contains(where: { speaksOfAnOrder($0) || buys($0) || !goingOn.isDisjoint(with: $0) && !$0.contains("cookies") }) { return true }
        if texts.contains(where: { $0.first.map(looking.contains) == true || $0.contains("cookies") }) || [.radio, .checkbox, .popUpButton].contains(element.role) { return false }
        return texts.isEmpty || intent.acts.contains(.pay)
    }

    private static func texts(of element: ScreenElement) -> [[String]] {
        [element.title, element.label, element.value, element.help].compactMap { $0.map(ShortcutHint.removed) }
            .map { RequestIntent.words(SafetyTextAnalysis.normalized($0)) }.filter { !$0.isEmpty }
    }

    // MARK: Words

    /// "Cancelar consulta", "Cancel order", "Agora não", with nothing else in it that buys. "Não, continuar sem seguro" goes on.
    private static func givesUp(_ texts: [[String]]) -> Bool {
        let rest = texts.map { $0.filter { !atOnce.contains($0) } }
        if rest.contains(where: { $0.first.map(ActionVerbs.cancel.contains) == true }) { return !rest.contains { buys(Array($0.dropFirst())) } }
        return rest.contains { $0.first.map(["nao", "not", "no"].contains) == true } && !rest.contains { buys($0) || !goingOn.isDisjoint(with: $0) }
    }

    /// Whether the words order, pay or close an order: "Comprar agora", "Confirmar reserva", "Pedido expresso". A noun alone does not:
    /// "Meu pedido", "Order history", "Formas de pagamento".
    private static func buys(_ words: [String]) -> Bool {
        if tellsHow(words) { return false }
        if closesAnOrder(words) || !atOnce.isDisjoint(with: words) || SendingPlace.signs(words) { return true }
        return words.indices.contains { index in
            let word = words[index], next = index + 1 < words.count ? words[index + 1] : nil
            guard verbs.contains(word), !(moving.contains(word) && next.map(moved.contains) == true) else { return false }
            guard nouns.contains(word) else { return true }
            let opens = index == 0 || ["e", "and", "ou", "or", "sim", "yes"].contains(words[index - 1])
            return opens && word != "reserva" && next?.allSatisfy(\.isNumber) != true && !RequestIntent.isNoun(word, before: next)
        }
    }

    /// A verb that ends something, right before what is ordered: "Enviar pedido", "Place your order".
    private static func closesAnOrder(_ words: [String]) -> Bool {
        words.indices.contains { index in
            // Without its accent, "dê" is also "de": it only opens a name when it is the verb ("Dê seu lance").
            let isSent = sending.contains(words[index]), isGiven = index == 0 && ["de", "da"].contains(words[0])
            guard isSent || isGiven || closing.contains(words[index]) else { return false }
            let rest = Array(words[(index + 1)...].drop { between.contains($0) })
            guard isSent else { return !objects.isDisjoint(with: rest.prefix(3)) }
            guard let object = rest.first, objects.contains(object) else { return false }
            // "Enviar pedido de amizade" and "Send order confirmation" send something else.
            return ["de", "do", "da"].contains(rest.dropFirst().first) ? !asked.contains(rest.dropFirst(2).first ?? "") : rest.count == 1 || ending.contains(rest[1])
        }
    }

    /// "Como pagar", "How to order": a page to read.
    private static func tellsHow(_ words: [String]) -> Bool { words.first.map(["como", "how"].contains) == true }

    /// "Transferir arquivos", "Transfer call".
    private static func movesFiles(_ words: [String]) -> Bool { !moving.isDisjoint(with: words) && !moved.isDisjoint(with: words) }

    private static func speaksOfAnOrder(_ words: [String]) -> Bool { !objects.isDisjoint(with: words) }

    private static let verbs = ActionVerbs.pay.union(ActionVerbs.bet).union(ActionVerbs.sell).union(ActionVerbs.forms(["alugar", "arrematar", "pedir"]))
        .union(["reserve", "rent", "reorder"])
    /// The same letters are also the name of what was ordered.
    private static let nouns: Set<String> = ["compra", "reserva", "order", "purchase", "book", "transfer", "bet", "aposta", "rent"]
    /// Beside sending, they pay for it: "Enviar e pagar", "Pay to reply".
    private static let spending = ActionVerbs.forms(["pagar", "comprar"]).union(["pay", "buy"])
    /// At the end of a button that subscribes, how often it charges: "Subscribe yearly", "Subscribe free trial".
    private static let byTime: Set<String> = ["monthly", "yearly", "annually", "weekly", "mensalmente", "anualmente", "trial"]
    private static let moving = ActionVerbs.forms(["transferir"]).union(["transfer"])
    private static let moved: Set<String> = ["arquivo", "arquivos", "foto", "fotos", "dados", "chamada", "ligacao", "file", "files", "photos", "data", "call"]
    private static let sending = ActionVerbs.forms(["enviar", "mandar"]).union(["send"])
    private static let closing = ActionVerbs.forms([
        "fechar", "efetuar", "realizar", "finalizar", "concluir", "completar", "confirmar", "aprovar", "autorizar", "aceitar", "continuar", "prosseguir", "avancar", "repetir",
    ]).union(RiskClassifier.offering.map(SafetyTextAnalysis.normalized)).subtracting(["de", "da"]).union([
        "faca", "ir", "submit", "complete", "confirm", "finish", "finalize", "approve", "authorize", "accept", "continue", "proceed", "go", "repeat",
    ])
    private static let objects: Set<String> = RiskClassifier.bets.union([
        "pedido", "pedidos", "compra", "compras", "pagamento", "pagamentos", "assinatura", "assinaturas", "reserva", "reservas", "doacao", "pix", "ted", "transferencia",
        "order", "orders", "purchase", "purchases", "payment", "payments", "subscription", "subscriptions", "booking", "bookings", "reservation", "donation", "transfer", "checkout",
        "lance", "lances", "oferta", "bid", "bids", "offer",
    ])
    private static let between: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "meu", "minha", "seu", "sua", "este", "esta", "esse", "essa", "novo", "nova", "the", "an", "my", "your", "this", "new", "to", "para", "pra",
    ]
    /// What people ask of each other, and not of a shop.
    private static let asked: Set<String> = ["amizade", "ajuda", "oracao", "musica", "contato", "conexao", "acesso", "participacao", "desculpas", "reembolso", "devolucao"]
    private static let ending: Set<String> = ["agora", "ja", "now", "again", "to", "for", "and", "e", "para", "pra", "com", "with", "por", "via"]
    /// Beside the name of an order, it is ordered at the press.
    private static let atOnce: Set<String> = ["agora", "ja", "now", "expresso", "expressa", "express", "rapido", "rapida", "quick", "instant", "clique", "click"]
    private static let goingOn = closing.union(sending).union(atOnce).union(ActionVerbs.forms(["garantir", "usar"])).union([
        "ok", "okay", "sim", "yes", "proximo", "proxima", "next", "seguinte", "pronto", "done", "quero", "aceito", "concordo", "agree", "entendi", "use", "get", "start", "comecar",
    ])
    /// They only look, go back or change what is there.
    private static let looking: Set<String> = ActionVerbs.forms(["voltar", "editar", "alterar", "trocar", "remover", "excluir", "adicionar", "calcular", "aplicar", "buscar", "mostrar", "ocultar"])
        .union(["ver", "veja", "carrinho", "detalhes", "ajuda", "menu", "inicio", "extrato", "saldo"])
        .union(["back", "view", "see", "show", "hide", "edit", "change", "remove", "add", "apply", "search", "cart", "details", "help", "home", "statement", "balance"])
}
