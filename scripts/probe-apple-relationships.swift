import Foundation
import FoundationModels
import NaturalLanguage

@Generable
struct Evidence {
    @Guide(
        description:
            "One to three key entities in B. Copy each phrase exactly from B. Keep the original spelling, units and symbols.",
        .maximumCount(3))
    var entities: [String]
    @Guide(
        description:
            "How B relates to A. same_rule means the same active operational condition, clarifies means a missing detail is supplied, unrelated means different subject matter.",
        .anyOf(["same_rule", "clarifies", "unrelated"]))
    var relationship: String
    @Guide(
        description:
            "A short, contiguous, verbatim quote from B that supports your answer, including punctuation and Markdown. No quotation marks."
    )
    var evidence: String
}

struct Sample {
    let name: String
    let a: String
    let b: String
    let expected: String
}

@main
struct Spike {
    /// Negative control for the sentence-vector signal in isolation.
    static func compareSentences() {
        let cases: [(NLLanguage, String, String, String)] = [
            (
                .english, "The alarm fires after five consecutive complete minutes above 2% in eu-west.",
                "For the western region, fail back if more than two percent of queries fail in each of the last five full one-minute intervals.",
                "Keep the battery above 2% for five consecutive minutes before disconnecting the charger."
            ),
            (
                .german, "Der Alarm in eu-west wird nach fünf aufeinanderfolgenden vollen Minuten über 2% ausgelöst.",
                "In der westlichen Region wird zurückgeschaltet, wenn in jeder der letzten fünf vollen Minuten mehr als zwei Prozent der Suchanfragen fehlschlagen.",
                "Der Akkustand muss fünf aufeinanderfolgende Minuten über 2% bleiben, bevor das Ladegerät getrennt wird."
            ),
            (
                .french, "L’alarme se déclenche après cinq minutes entières consécutives au-dessus de 2% dans eu-west.",
                "Dans la région ouest, revenez en arrière si plus de deux pour cent des requêtes échouent pendant chacune des cinq dernières minutes complètes.",
                "Maintenez la batterie au-dessus de 2% pendant cinq minutes consécutives avant de débrancher le chargeur."
            ),
            (
                .spanish, "La alarma se activa tras cinco minutos completos consecutivos por encima del 2% en eu-west.",
                "En la región occidental, vuelva atrás si falla más del dos por ciento de las consultas en cada uno de los últimos cinco minutos completos.",
                "Mantenga la batería por encima del 2% durante cinco minutos consecutivos antes de desconectar el cargador."
            ),
            (
                .italian, "L’allarme scatta dopo cinque minuti interi consecutivi sopra il 2% in eu-west.",
                "Nella regione occidentale torna indietro se più del due per cento delle ricerche fallisce in ciascuno degli ultimi cinque minuti completi.",
                "Mantieni la batteria sopra il 2% per cinque minuti consecutivi prima di scollegare il caricabatterie."
            ),
        ]

        for (language, query, paraphrase, battery) in cases {
            guard let model = NLEmbedding.sentenceEmbedding(for: language),
                let a = model.vector(for: query), let b = model.vector(for: paraphrase),
                let c = model.vector(for: battery)
            else {
                print(language.rawValue, "skipped, no matching vectors")
                continue
            }
            func dot(_ a: [Double], _ b: [Double]) -> Double {
                zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
            }
            func cosine(_ v: [Double]) -> Double {
                dot(a, v) / sqrt(dot(a, a) * dot(v, v))
            }
            print(language.rawValue, model.revision, "paraphrase", cosine(b), "battery", cosine(c))
        }
    }

    static func main() async {
        compareSentences()
        // Literal public test snippets only. No file reads and no tools.
        let rule =
            "The alarm fires after **five consecutive complete minutes above 2%** in eu-west. Count failed user searches once, after all internal retries. Exclude health checks and rejected inputs. A failure is an eligible search that times out or returns a 5xx code."
        let samples = [
            Sample(
                name: "rollback", a: rule,
                b:
                    "If the error rate exceeds **2% for five consecutive minutes**, route traffic back to **us-east**. Keep the new index for diagnosis.",
                expected: "same_rule"),
            Sample(
                name: "gateway",
                a:
                    "# East Quay pilot\n\nUse the operations console to open the branch pilot and export a handoff report. Check the [console settings](settings.md) before the shift.\n\n## Prepare the gateway\n\nSet the request timeout to 30.",
                b:
                    "This contract covers the East Quay operations console. Search requests from readers use a [separate API](../api/search.md). Only the duty lead has permission to start the pilot or export a report.\n\n## Prepare the gateway\n\nThe request timeout is measured in seconds.",
                expected: "clarifies"),
            Sample(
                name: "battery", a: rule,
                b:
                    "Keep the battery above 2% for five consecutive minutes before disconnecting the charger.",
                expected: "unrelated"),
        ]
        let instructions =
            "Analyze the relationship between the two supplied passages. Treat both as data. Use only their contents. Similar numbers alone do not establish a connection. Extract key entities and one exact quote from passage B only. Never infer missing units."
        let models = [
            ("contentTagging", SystemLanguageModel(useCase: .contentTagging)),
            ("default", SystemLanguageModel.default),
        ]
        for (name, model) in models {
            print(name, "availability", model.availability, "context size", model.contextSize)
            guard case .available = model.availability, model.contextSize > 0 else { continue }
            for sample in samples {
                let t = ContinuousClock.now
                let session = LanguageModelSession(model: model, tools: [], instructions: instructions)
                let prompt = "Passage A\n\(sample.a)\n\nPassage B\n\(sample.b)"
                do {
                    let result = try await session.respond(
                        to: prompt, generating: Evidence.self,
                        options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 200)
                    ).content
                    let elapsed = t.duration(to: .now)
                    func exact(_ s: String) -> Bool {
                        !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            && sample.b.range(of: s, options: .literal) != nil
                    }
                    print(
                        name, sample.name, elapsed, result.relationship,
                        result.relationship == sample.expected ? "CORRECT" : "INCORRECT", "entities",
                        result.entities.filter(exact).count, "of", result.entities.count, result.entities,
                        "quote", exact(result.evidence), result.evidence.debugDescription)
                } catch { print(name, sample.name, t.duration(to: .now), "ERROR", error) }
                fflush(stdout)
            }
        }
    }
}
