import Observation
import UIKit
import WebKit

/// Un morceau tel qu'UG le liste : recherche, classement ou « morceaux proches ». Ses paroles se chargent à part, une par une.
struct TabInfo: Codable, Hashable, Identifiable {
    let url: String
    let title: String
    let artist: String
    let type: String?
    let version: Int?
    let rating: Double?
    let votes: Int?

    var id: String { url }
}

extension TabInfo {
    /// Un morceau de la bibliothèque, à demander à UG comme les autres.
    init(_ song: Song) {
        self.init(url: song.url, title: song.title, artist: song.artist, type: song.type, version: nil, rating: nil, votes: nil)
    }
}

typealias SearchResult = TabInfo

struct LoadedSong: Decodable {
    let url: String
    let title: String
    let artist: String
    let text: String
    /// Les morceaux proches qu'UG joint à chaque page : aucune requête de plus.
    var recommended: [TabInfo]
}

/// Sans réseau, c'est l'URLError de la navigation qui remonte, aussitôt.
enum LoadError: Error {
    /// UG demande une vérification : on propose la page, on ne la contourne pas.
    case needsBrowser
    case failed
    case timedOut
    /// Tab interactive (Official, Pro…) : UG n'en donne pas les paroles en texte.
    case noText
}

/// Les listes toutes faites d'UG.
enum Chart: Hashable, Codable {
    case topFrance, topWorld, decade(Int), genre(Int, name: String)

    var title: String {
        switch self {
        case .topFrance: "Top 100 en France"
        case .topWorld: "Top 50 mondial"
        case .decade(let year): year < 2000 ? "Années \(year % 100)" : "Années \(year)"
        case .genre(_, let name): name
        }
    }

    /// Numéros des genres chez UG.
    static let genres: [(id: Int, name: String)] = [
        (14, "Pop"), (4, "Rock"), (666, "Folk"), (1787, "R&B, funk et soul"), (84, "Jazz"), (99, "Blues"),
        (680, "Musiques de film"), (195, "Musiques du monde"), (49, "Country"), (45, "Hip-hop"), (16, "Électronique"),
        (85, "Disco"), (1781, "Reggae et ska"), (8, "Metal"), (216, "Classique"),
    ]
    static let decades = [2020, 2010, 2000, 1990, 1980, 1970, 1960, 1950]

    fileprivate var address: String {
        let explore = "https://www.ultimate-guitar.com/explore?type[]=Chords"
        return switch self {
        // shortcut: UG choisit le pays d'après l'adresse IP, à l'étranger ce sera le top local ; explore?country_chart=11 force la France, mais en 50 lignes.
        case .topFrance: "https://www.ultimate-guitar.com/top/tabs"
        case .topWorld: explore + "&country_chart=1"
        case .decade(let year): explore + "&decade[]=\(year)"
        case .genre(let id, _): explore + "&genres[]=\(id)"
        }
    }
}

/// Page web cachée qui charge, à la demande de l'utilisateur, la recherche, le classement ou le morceau qu'il a choisi.
/// Elle partage la session du navigateur intégré, donc le compte UG connecté.
@MainActor
@Observable
final class UGLoader {
    @ObservationIgnored private let queue = PageQueue()
    @ObservationIgnored private let reader = PageReader()
    @ObservationIgnored private var lastLoad: ContinuousClock.Instant?

    /// Appelé à chaque tab chargée, d'où qu'elle vienne : « Découvrir » en retient les morceaux proches.
    @ObservationIgnored var onSong: ((LoadedSong) -> Void)?
    /// UG demande une vérification, quelle que soit la page : les chargements en série s'arrêtent aussi.
    @ObservationIgnored var onBlocked: (() -> Void)?

    /// Créée au premier chargement : SwiftUI refabrique UGLoader() à chaque passage, une page web à chaque fois pesait pour rien.
    @ObservationIgnored private lazy var webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        reader.install(in: configuration.userContentController)
        // Très large : UG coupe ses lignes selon la largeur disponible, ce qui décalerait les accords.
        let view = WKWebView(frame: CGRect(x: -3000, y: 0, width: 1500, height: 1000), configuration: configuration)
        view.navigationDelegate = reader
        return view
    }()

    /// `inBackground` : chargement en série, qui cède la page à un morceau touché puis reprend.
    func song(at url: String, inBackground: Bool = false) async throws -> LoadedSong {
        let wanted = Song(url: url, title: "", artist: "").tabID
        let page = try await page(at: url, inBackground ? .background : .tap)
        guard let song = page.song else { throw page.isInteractive ? LoadError.noText : .failed }
        // Numéro UG et non adresse : UG peut rediriger vers l'autre forme du lien, mais jamais d'autres paroles sous ce titre.
        guard wanted == nil || Song(url: song.url, title: "", artist: "").tabID == wanted else { throw LoadError.failed }
        onSong?(song)
        return song
    }

    func search(_ query: String) async throws -> [SearchResult] {
        var found = try await searchPages(query)
        // UG exige tous les mots : « La foule sentimentale » trouve mieux sans son article.
        let short = query.replacing(/^(?i)(la|le|les|l'|un|une|the)\s*/, with: "")
        if found.count < 5, short != query, !short.isEmpty {
            let more = try await searchPages(short)
            found += more.filter { item in !found.contains { $0.url == item.url } }
        }
        return found
    }

    private func searchPages(_ query: String) async throws -> [SearchResult] {
        var found: [SearchResult] = []
        // Tout encoder : un « + » ou un « & » du titre changerait la demande.
        let value = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? query
        for number in 1...2 {
            let page = try await page(at: "https://www.ultimate-guitar.com/search.php?search_type=title&value=\(value)&page=\(number)", .browse)
            // Sans données, ce n'est pas « aucun résultat » : la page n'a rien dit.
            guard let tabs = page.tabs else { throw LoadError.failed }
            found += tabs
            if number >= page.pages ?? 1 || found.count >= 25 { break }
        }
        return found
    }

    /// Une seule page d'UG, dans son ordre ; plusieurs versions d'un morceau n'y prennent qu'une ligne, la mieux notée.
    func chart(_ chart: Chart) async throws -> [TabInfo] {
        guard let tabs = try await page(at: chart.address, .browse).tabs else { throw LoadError.failed }
        var rows: [TabInfo] = []
        var places: [String: Int] = [:]
        for tab in tabs {
            let key = "\(tab.title)|\(tab.artist)".folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            if let place = places[key] {
                if (tab.rating ?? 0) > (rows[place].rating ?? 0) { rows[place] = tab }
            } else {
                places[key] = rows.count
                rows.append(tab)
            }
        }
        return rows
    }

    private func page(at address: String, _ rank: PageQueue.Rank) async throws -> PageReader.Page {
        guard let url = URL(string: address) else { throw LoadError.failed }
        return try await queue.run(rank) { [self] in
            // Des touchers rapides ne partent pas en rafale : remplacé pendant l'attente, un morceau n'est jamais demandé.
            if let lastLoad { try await Task.sleep(until: lastLoad + .seconds(1), clock: .continuous) }
            lastLoad = .now
            attachIfNeeded()
            do {
                return try await reader.load(url, in: webView)
            } catch LoadError.needsBrowser {
                // Avant de rendre la page : la demande suivante partirait aussitôt.
                onBlocked?()
                queue.refuseWaiting(LoadError.needsBrowser)
                throw LoadError.needsBrowser
            }
        }
    }

    private func attachIfNeeded() {
        guard webView.superview == nil else { return }
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first
        window?.addSubview(webView)
    }
}

/// Une seule page web, donc une page à la fois. Une demande plus pressée interrompt celle en cours,
/// qui reprend ensuite d'elle-même : son appelant attend un peu plus, sans voir d'erreur.
@MainActor
final class PageQueue {
    /// Du moins au plus pressé : chargement en série, recherche et classements, morceau touché.
    enum Rank: Int { case background, browse, tap }

    private final class Turn {
        let rank: Rank
        let number: Int
        var start: CheckedContinuation<Void, Error>?
        var stop: (() -> Void)?
        var isInterrupted = false

        init(rank: Rank, number: Int) {
            self.rank = rank
            self.number = number
        }
    }

    /// Reste occupé pendant la passation : personne ne double celui dont c'est le tour.
    private var current: Turn?
    private var waiting: [Turn] = []
    private var count = 0

    /// `work` doit s'arrêter dès qu'il est annulé : c'est ce qui libère la page.
    func run<T>(_ rank: Rank, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        count += 1
        let turn = Turn(rank: rank, number: count)
        while true {
            try await wait(for: turn)
            // Tâche à part : une interruption l'arrête sans annuler l'appelant.
            let job = Task { try await work() }
            turn.stop = { job.cancel() }
            if turn.isInterrupted { job.cancel() }
            let result = await withTaskCancellationHandler { await job.result } onCancel: { job.cancel() }
            let resumes = turn.isInterrupted
            turn.isInterrupted = false
            turn.stop = nil
            passOn()
            guard resumes, case .failure(let error) = result, error is CancellationError else { return try result.get() }
            // Pas dans la foulée du morceau touché : les requêtes en série restent espacées.
            if rank == .background { try await Task.sleep(for: .seconds(2)) }
        }
    }

    private func wait(for turn: Turn) async throws {
        try Task.checkCancellation()
        guard let current else {
            self.current = turn
            return
        }
        if current.rank.rawValue < turn.rank.rawValue {
            current.isInterrupted = true
            current.stop?()
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                turn.start = $0
                waiting.append(turn)
            }
        } onCancel: {
            Task { @MainActor in self.leave(turn) }
        }
    }

    /// Annulé pendant l'attente : il sort tout de suite, sauf si son tour vient d'arriver.
    private func leave(_ turn: Turn) {
        guard let index = waiting.firstIndex(where: { $0 === turn }) else { return }
        waiting.remove(at: index)
        turn.start?.resume(throwing: CancellationError())
    }

    /// Ceux qui attendent reçoivent la même réponse, sans demander leur page.
    func refuseWaiting(_ error: Error) {
        waiting.forEach { $0.start?.resume(throwing: error) }
        waiting = []
    }

    /// Au plus pressé, puis au plus ancien : un interrompu garde son numéro, donc sa place.
    private func passOn() {
        current = waiting.max { ($0.rank.rawValue, -$0.number) < ($1.rank.rawValue, -$1.number) }
        waiting.removeAll { $0 === current }
        current?.start?.resume()
    }
}

/// Lit une page d'UG dans la page cachée, dès que ses données sont là, en 10 secondes au plus.
@MainActor
private final class PageReader: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    struct Page: Decodable {
        let isBlocked: Bool
        /// Tab Official, Pro… : elle se lit seulement sur le site.
        let isInteractive: Bool
        /// Absent si la page n'a pas de paroles en texte.
        let song: LoadedSong?
        /// Les « Chords » d'une recherche ou d'un classement ; absent si la page est arrivée sans données.
        let tabs: [TabInfo]?
        let pages: Int?
    }

    private var pending: CheckedContinuation<Page, Error>?
    /// Numéro du chargement : un délai ou une annulation en retard ne touche pas le suivant.
    private var number = 0
    private var navigation: WKNavigation?
    /// La page précédente reste en place jusque-là : ce qu'elle envoie encore n'est pas la réponse attendue.
    private var hasCommitted = false
    private var status = 0

    func install(in content: WKUserContentController) {
        // Monde à part : les scripts d'UG ne voient pas les nôtres.
        content.add(self, contentWorld: .defaultClient, name: "page")
        content.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentStart,
                                           forMainFrameOnly: true, in: .defaultClient))
        // Simple allègement : si la compilation échoue, la lecture marche quand même.
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "page-cachee", encodedContentRuleList: Self.rules) { [weak content] list, _ in
            if let list { content?.add(list) }
        }
    }

    func load(_ url: URL, in webView: WKWebView) async throws -> Page {
        try Task.checkCancellation()
        number += 1
        let mine = number
        hasCommitted = false
        status = 0
        let limit = Task {
            try await Task.sleep(for: .seconds(10))
            finish(mine, .failure(LoadError.timedOut))
        }
        defer { limit.cancel() }
        do {
            let page = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation {
                    pending = $0
                    navigation = webView.load(URLRequest(url: url))
                }
            } onCancel: {
                Task { @MainActor in self.finish(mine, .failure(CancellationError())) }
            }
            if page.isBlocked { throw LoadError.needsBrowser }
            return page
        } catch {
            webView.stopLoading()
            throw error
        }
    }

    private func finish(_ load: Int, _ result: Result<Page, Error>) {
        guard load == number else { return }
        pending?.resume(with: result)
        pending = nil
    }

    func userContentController(_ content: WKUserContentController, didReceive message: WKScriptMessage) {
        guard hasCommitted, let json = message.body as? String else { return }
        finish(number, Result { try JSONDecoder().decode(Page.self, from: Data(json.utf8)) }.mapError { _ in LoadError.failed })
    }

    /// Un geste, une page : sur un écran tactile, UG recharge sa page d'elle-même, parfois en boucle. Les redirections du serveur, elles, passent.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        hasCommitted && action.targetFrame?.isMainFrame != false ? .cancel : .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.isForMainFrame { status = (response.response as? HTTPURLResponse)?.statusCode ?? 0 }
        return .allow
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if navigation === self.navigation { hasCommitted = true }
    }

    /// Une page d'erreur : ses données, si elle en avait, sont déjà arrivées. Sinon, c'est le script qui conclut.
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === self.navigation, status >= 400 else { return }
        // Accès refusé ou trop de demandes : on s'arrête comme pour une vérification.
        finish(number, .failure([403, 429].contains(status) ? LoadError.needsBrowser : .failed))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if navigation === self.navigation { finish(number, .failure(error)) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if navigation === self.navigation { finish(number, .failure(error)) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(number, .failure(LoadError.failed))
    }

    /// Images, styles, polices, médias et domaines tiers (publicités, traceurs) : inutiles pour lire le texte.
    /// Les vérifications de Cloudflare, elles, passent toujours entières.
    private static let rules = #"""
    [
      {"trigger": {"url-filter": ".*", "load-type": ["third-party"]}, "action": {"type": "block"}},
      {"trigger": {"url-filter": ".*", "resource-type": ["image", "style-sheet", "font", "media", "svg-document", "other"]}, "action": {"type": "block"}},
      {"trigger": {"url-filter": "/cdn-cgi/"}, "action": {"type": "ignore-previous-rules"}},
      {"trigger": {"url-filter": "^https://challenges\\.cloudflare\\.com/"}, "action": {"type": "ignore-previous-rules"}}
    ]
    """#

    /// Les données sont dans le document d'origine (.js-store) et les scripts d'UG les en retirent : on les lit dès leur arrivée.
    private static let script = #"""
    (function(){
      var done=false;
      // UG écrit « No&euml;l » dans ses listes.
      function plain(s){var box=document.createElement('textarea');box.innerHTML=s||'';return box.value}
      function row(t){return {url:t.tab_url,title:plain(t.song_name),artist:plain(t.artist_name),type:t.type,
        version:t.version||null,rating:t.rating||null,votes:t.votes||null}}
      function chords(list){return (Array.isArray(list)?list:[]).filter(function(t){return t&&t.type==='Chords'&&t.tab_url}).map(row)}
      function send(page){
        if(done)return;
        done=true;
        webkit.messageHandlers.page.postMessage(JSON.stringify(page));
      }
      function song(text,data){
        var m=document.title.match(/^(.*?)\s+(?:CHORDS|TAB)\b.*?\bby\s+(.*?)\s+@/i),tab=data.tab||{};
        return {url:location.origin+location.pathname,title:plain(tab.song_name)||(m?m[1]:document.title),
          artist:plain(tab.artist_name)||(m?m[2]:''),text:text.replace(/\r/g,''),recommended:chords(data.recommended_tabs)};
      }
      var data=null;
      function read(){
        if(done||data)return;
        try{data=JSON.parse(document.querySelector('.js-store').dataset.content).store.page.data}catch(e){}
        if(!data)return;
        var text=null,isInteractive=/^(Official|Pro|Power|Video)$/.test((data.tab||{}).type);
        try{text=data.tab_view.wiki_tab.content.replace(/\[\/?(?:ch|tab)\]/g,'')}catch(e){}
        // Des accords sans texte dans les données : la page l'affichera peut-être. Une tab interactive, jamais.
        if(!text&&!isInteractive&&/^\/tab\//.test(location.pathname))return;
        send({isBlocked:false,isInteractive:isInteractive,song:text?song(text,data):null,
          tabs:chords(data.results||data.tabs||(data.data||{}).tabs),pages:(data.pagination||{}).total||1});
      }
      new MutationObserver(function(_,observer){read();if(done)observer.disconnect()}).observe(document,{childList:true,subtree:true});
      document.addEventListener('DOMContentLoaded',function(){
        read();
        if(done)return;
        // Seulement sans données : une chanson peut s'appeler « Just a moment ».
        if(!data&&/just a moment|verify you are human|captcha/i.test(document.title+' '+(document.body?document.body.innerText.slice(0,300):'')))return send({isBlocked:true,isInteractive:false});
        // Le texte affiché arrive par étapes : on attend qu'il ne bouge plus, 3 secondes au plus.
        var before='',turns=0,timer=setInterval(function(){
          var pre=[].slice.call(document.querySelectorAll('pre')).sort(function(a,b){return b.innerText.length-a.innerText.length})[0];
          var text=pre&&pre.innerText.trim().length>=20?pre.innerText:'';
          var isStable=text&&text===before;
          before=text;
          if(!isStable&&++turns<6)return;
          clearInterval(timer);
          send({isBlocked:false,isInteractive:false,song:isStable?song(text,data||{}):null});
        },500);
      });
    })()
    """#
}
