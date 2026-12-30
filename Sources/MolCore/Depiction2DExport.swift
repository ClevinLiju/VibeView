import Foundation

// File formats for a 2D depiction: ChemDraw CDXML (ACS Document 1996 settings) and a 2D MDL molfile (V2000).

extension Depiction {
    /// ChemDraw CDXML. Coordinates in points (bond 14.4 pt, ACS 1996), y down. Opens in ChemDraw as an editable
    /// structure; heteroatom labels carry their hydrogens ("OH", "NH2") and formal charges.
    /// A `pseudoLabel` is written as typed, at the atom's place (R<n> as a generic nickname, anything else unspecified).
    public func cdxml(bondLength: Double = 14.4, subscriptDigits: Bool = false) -> String {
        let (lo, hi) = bounds
        let margin = 30.0
        func X(_ i: Int) -> Double { (points[i].x - lo.x) * bondLength + margin }
        func Y(_ i: Int) -> Double { (hi.y - points[i].y) * bondLength + margin }
        func f(_ v: Double) -> String { String(format: "%.2f", v) }
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") }
        let adj = molecule.adjacency()
        var out = """
        <?xml version="1.0" encoding="UTF-8" ?>
        <!DOCTYPE CDXML SYSTEM "http://www.cambridgesoft.com/xml/cdxml.dtd" >
        <CDXML CreationProgram="VibeView" BondLength="\(f(bondLength))" LineWidth="0.6" BoldWidth="2" BondSpacing="18" \
        HashSpacing="2.5" MarginWidth="1.6" ChainAngle="120" LabelFont="3" LabelSize="10" LabelFace="96" CaptionFont="3" CaptionSize="10" \
        HideImplicitHydrogens="no" ShowAtomQuery="yes" ShowAtomStereo="no" ShowBondQuery="yes" ShowBondStereo="no">
        <fonttable><font id="3" charset="iso-8859-1" name="Arial"/></fonttable>
        <page id="1" BoundingBox="0 0 \(f((hi.x - lo.x) * bondLength + 2 * margin)) \(f((hi.y - lo.y) * bondLength + 2 * margin))">
        <fragment id="2">

        """
        let nodeBase = 1000, bondBase = 5000
        for (i, a) in molecule.atoms.enumerated() {
            let z = a.atomicNumber
            var attrs = "id=\"\(nodeBase + i)\" p=\"\(f(X(i))) \(f(Y(i)))\" Z=\"\(i + 1)\""
            let pseudo = a.pseudoLabel
            if let l = pseudo {
                attrs += PseudoLabel.rGroup(l) != nil ? " NodeType=\"GenericNickname\" GenericNickname=\"\(l)\"" : " NodeType=\"Unspecified\""
                attrs += " NeedsClean=\"yes\""
            } else if z != 6 || a.isotope != nil { attrs += " Element=\"\(z)\" NumHydrogens=\"\(hydrogenCount[i])\" NeedsClean=\"yes\"" }
            if let n = a.isotope { attrs += " Isotope=\"\(n)\"" }
            if formalCharge[i] != 0 { attrs += " Charge=\"\(formalCharge[i])\"" }
            let labelled = z != 6 || a.isotope != nil || formalCharge[i] != 0 || adj[i].isEmpty
            if let l = pseudo {
                let left = StructureDrawing.extendsLeft(i, points: points, adj: adj)
                let (x0, x1) = StructureDrawing.labelExtent(l, left: left, subscriptDigits: subscriptDigits)
                let just = left ? "Right" : "Left"
                let (base, digits) = subscriptDigits ? PseudoLabel.splitTrailingDigits(l) : (l, "")
                out += "<n \(attrs) AS=\"N\"><t p=\"\(f(X(i) + (left ? x1 : x0) * 10)) \(f(Y(i) + 3.5))\" LabelJustification=\"\(just)\" LabelAlignment=\"\(just)\">"
                out += "<s font=\"3\" size=\"10\" face=\"0\">\(esc(base))</s>"
                if !digits.isEmpty { out += "<s font=\"3\" size=\"10\" face=\"32\">\(digits)</s>" }
                out += "</t></n>\n"
            } else if labelled {
                let deuterium = z == 1 && (a.isotope == 2 || a.isotope == 3)
                let sym = z == 0 ? "X" : deuterium ? a.isotopeSymbol : (a.isotope.map(String.init) ?? "") + Elements.element(z).symbol
                let h = hydrogenCount[i] == 0 ? "" : hydrogenCount[i] == 1 ? "H" : "H\(hydrogenCount[i])"
                // Bonds coming from the right put the hydrogens on the left (HO–, H2N–).
                var mean = 0.0
                for j in adj[i] { mean += points[j].x - points[i].x }
                let left = !adj[i].isEmpty && mean > 0.25 * Double(adj[i].count)
                let text = left ? h + sym : sym + h
                let just = left ? "Right" : "Left"
                out += "<n \(attrs) AS=\"N\"><t p=\"\(f(X(i) + (left ? 3.5 : -3.5))) \(f(Y(i) + 3.5))\" LabelJustification=\"\(just)\" LabelAlignment=\"\(just)\">"
                out += "<s font=\"3\" size=\"10\" face=\"96\">\(esc(text))</s></t></n>\n"
            } else {
                out += "<n \(attrs) AS=\"N\"/>\n"
            }
        }
        for (k, b) in molecule.bonds.enumerated() {
            let order: String
            switch displayOrders[k] {
            case .double: order = " Order=\"2\""
            case .triple: order = " Order=\"3\""
            case .aromatic: order = " Order=\"1.5\""
            case .single: order = ""
            }
            // Wedges: ChemDraw draws them from B (narrow) to E.
            var from = b.a, to = b.b, display = ""
            if let w = wedges[k] {
                from = w.from; to = w.from == b.a ? b.b : b.a
                display = w.kind == .solid ? " Display=\"WedgeBegin\"" : " Display=\"WedgedHashBegin\""
            }
            out += "<b id=\"\(bondBase + k)\" Z=\"\(molecule.atoms.count + k + 1)\" B=\"\(nodeBase + from)\" E=\"\(nodeBase + to)\"\(order)\(display)/>\n"
        }
        out += "</fragment>\n</page>\n</CDXML>\n"
        return out
    }

    /// 2D MDL molfile (V2000) with the drawing's coordinates (bond 1.5 Å) and implicit hydrogens; charges as M  CHG.
    public func molfile2D(bondLength: Double = 1.5) -> String {
        func pad(_ s: String, _ w: Int) -> String { String(repeating: " ", count: max(0, w - s.count)) + s }
        let n = molecule.atoms.count, nb = molecule.bonds.count
        let title = molecule.title.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")   // one line
        var out = String(title.prefix(80)) + "\n  VibeView      2D\n\n"
        out += pad("\(min(n, 999))", 3) + pad("\(min(nb, 999))", 3) + "  0  0  0  0  0  0  0  0999 V2000\n"
        for (i, a) in molecule.atoms.enumerated() {
            let x = String(format: "%.4f", points[i].x * bondLength), y = String(format: "%.4f", points[i].y * bondLength)
            let sym = PseudoLabel.mdlSymbol(a) ?? (a.atomicNumber == 0 ? "*" : Elements.element(a.atomicNumber).symbol)
            out += pad(x, 10) + pad(y, 10) + pad("0.0000", 10) + " " + sym.padding(toLength: 3, withPad: " ", startingAt: 0)
                + " 0  0  0  0  0  0  0  0  0  0  0  0\n"
        }
        for (k, b) in molecule.bonds.enumerated() {
            let o: Int
            switch displayOrders[k] { case .single: o = 1; case .double: o = 2; case .triple: o = 3; case .aromatic: o = 4 }
            // stereo field: 1 = wedge, 6 = hash, from the first atom (the stereocentre)
            var first = b.a, second = b.b, st = 0
            if let w = wedges[k] { first = w.from; second = w.from == b.a ? b.b : b.a; st = w.kind == .solid ? 1 : 6 }
            out += pad("\(first + 1)", 3) + pad("\(second + 1)", 3) + pad("\(o)", 3) + pad("\(st)", 3) + "  0  0  0\n"
        }
        out += PseudoLabel.mdlPropertyLines(molecule)
        let charged = formalCharge.enumerated().filter { $0.element != 0 }
        for chunk in stride(from: 0, to: charged.count, by: 8) {
            let part = charged[chunk..<min(chunk + 8, charged.count)]
            out += "M  CHG" + pad("\(part.count)", 3) + part.map { pad("\($0.offset + 1)", 4) + pad("\($0.element)", 4) }.joined() + "\n"
        }
        out += "M  END\n"
        return out
    }
}
