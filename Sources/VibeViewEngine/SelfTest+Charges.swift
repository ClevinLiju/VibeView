import Foundation

// `--selftest` checks for atomic charge schemes: doc.result `charges` / `chargeSchemes` and the console `charges`
// command (Methods+Charges.swift, MolCommand/ChargesCommand.swift).

extension SelfTest {
    static func runCharges(call: Call, check: Report, err: (JSON) -> String, waterXYZ: String, dataDirectory: String?) async {
        // A structure without a calculation: no schemes, and `charges` says so.
        let w = await call("doc.openText", ["text": .string(waterXYZ), "fileName": "water.xyz"])
        let wid = w["result"]?["docId"]?.stringValue ?? ""
        let none = await call("command.execute", ["docId": .string(wid), "line": "charges"])
        let r0 = none["result"]?["results"]?.arrayValue?.first
        check("console charges without output", r0?["success"]?.boolValue == false
              && (r0?["messages"]?.arrayValue?.first?["text"]?.stringValue ?? "").contains("no atomic charges"), err(none))

        guard let dir = dataDirectory else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent("io/orca/water_optfreq.out")
        guard var text = try? String(contentsOf: url, encoding: .utf8) else { return }
        text += "\n--------------------------------\nCHELPG Charges            \n--------------------------------\n  0   O   :      -0.805584\n  1   H   :       0.402792\n  2   H   :       0.402792\n--------------------------------\nTotal charge:    -0.000000\n"
        let o = await call("doc.openText", ["text": .string(text), "fileName": "water_chelpg.out"])
        let id = o["result"]?["docId"]?.stringValue ?? ""
        let r = await call("doc.result", ["docId": .string(id)])
        let names = r["result"]?["chargeSchemes"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
        let charges = r["result"]?["charges"]
        check("doc.result chargeSchemes", names.first == "Mulliken" && names.contains("Löwdin") && names.contains("ChelpG")
              && charges?["ChelpG"]?.arrayValue?.count == 3 && charges?["Loewdin"] == nil
              && (r["result"]?["chargeSchemes"]?.arrayValue?.first?["help"]?.stringValue ?? "").contains("Mulliken"),
              "\(names) \(err(r))")

        // `charges` lists the schemes with the active one in brackets, then one line per atom.
        let list = await call("command.execute", ["docId": .string(id), "line": "charges", "chargeScheme": "ChelpG"])
        let msgs = list["result"]?["results"]?.arrayValue?.first?["messages"]?.arrayValue?.compactMap { $0["text"]?.stringValue } ?? []
        check("console charges list", msgs.count == 4 && msgs[0].contains("[ChelpG]") && msgs[1].contains("-0.8056")
              && list["result"]?["view"]?.isNull != false, msgs.joined(separator: " | ") + err(list))
        // `charges loewdin` picks Löwdin (any spelling) and asks the view to colour by it.
        let pick = await call("command.execute", ["docId": .string(id), "line": "charges loewdin"])
        check("console charges <scheme>", pick["result"]?["view"]?["charges"]?["scheme"]?.stringValue == "Löwdin", err(pick))
        let off = await call("command.execute", ["docId": .string(id), "line": "charges off"])
        check("console charges off", off["result"]?["view"]?["charges"]?["off"]?.boolValue == true, err(off))
        let bad = await call("command.execute", ["docId": .string(id), "line": "charges bader"])
        let br = bad["result"]?["results"]?.arrayValue?.first
        check("console charges unknown scheme", br?["success"]?.boolValue == false
              && (br?["messages"]?.arrayValue?.first?["text"]?.stringValue ?? "").contains("ChelpG"), err(bad))
    }
}
