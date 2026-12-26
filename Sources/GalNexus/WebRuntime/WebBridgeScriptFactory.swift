import Foundation
import WebKit

public enum WebBridgeScriptFactory {
    public static func makeBootScripts(
        saveStore: WebSavePersistenceStore,
        windowsFontMappings: [String: String],
        customGameFontFileName: String?,
        textHookEnabled: Bool
    ) -> [WKUserScript] {
        let lsJSON = saveStore.snapshotLocalStorageJSON()
        let idbJSON = saveStore.snapshotIndexedDBJSON()
        let fontCSS = buildFontFaceCSS(
            windowsFontMappings: windowsFontMappings,
            customGameFontFileName: customGameFontFileName
        )
        let escapedFontCSS = jsonEscapeString(fontCSS)

        let bootPayloadScript = """
        window.__GALNEXUS_BOOT__ = {
          localStorageSnapshot: \(lsJSON),
          indexedDBSnapshot: \(idbJSON),
          fontCSS: \(escapedFontCSS),
          textHookEnabled: \(textHookEnabled ? "true" : "false")
        };
        """

        let bridgeSource = loadBridgeScriptSource()

        let bootUserScript = WKUserScript(
            source: bootPayloadScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        let bridgeUserScript = WKUserScript(
            source: bridgeSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        return [bootUserScript, bridgeUserScript]
    }

    public static func buildFontFaceCSS(
        windowsFontMappings: [String: String],
        customGameFontFileName: String?
    ) -> String {
        var rules: [String] = []
        for (alias, targetFile) in windowsFontMappings where !targetFile.isEmpty {
            let encodedFile = targetFile.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? targetFile
            let safeAlias = alias.replacingOccurrences(of: "'", with: "")
            rules.append(
                "@font-face { font-family: '\(safeAlias)'; src: url('/__galnexus__/fonts/\(encodedFile)'); font-display: swap; }"
            )
        }
        rules.append(
            "@font-face { font-family: 'GalNexusFallbackCJK'; src: url('/__galnexus__/fonts/default.ttf'); font-display: swap; }"
        )
        if let customFile = customGameFontFileName, !customFile.isEmpty {
            let encoded = customFile.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? customFile
            rules.append(
                "@font-face { font-family: 'GalNexusCustomFont'; src: url('/__galnexus__/fonts/\(encoded)'); font-display: swap; }"
            )
            rules.append(
                "body, .message_inner, .TextBox_textElement, [data-component='text-box'], .dialogue-text, tw-passage { font-family: 'GalNexusCustomFont', 'GalNexusFallbackCJK', sans-serif; }"
            )
        } else {
            rules.append(
                "body, .message_inner, .TextBox_textElement, [data-component='text-box'], .dialogue-text, tw-passage { font-family: -apple-system, 'GalNexusFallbackCJK', sans-serif; }"
            )
        }
        return rules.joined(separator: "\n")
    }

    private static func jsonEscapeString(_ raw: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [raw], options: []),
              let str = String(data: data, encoding: .utf8),
              str.count >= 2 else {
            return "\"\""
        }
        return String(str.dropFirst().dropLast())
    }

    private static let cachedBridgeSource: String = {
        if let url = Bundle.main.url(forResource: "galnexus_web_bridge", withExtension: "js"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        for bundle in Bundle.allBundles {
            if let url = bundle.url(forResource: "galnexus_web_bridge", withExtension: "js"),
               let text = try? String(contentsOf: url, encoding: .utf8) {
                return text
            }
        }
        return ""
    }()

    private static func loadBridgeScriptSource() -> String {
        cachedBridgeSource
    }
}
