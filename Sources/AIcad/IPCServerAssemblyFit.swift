import Foundation

extension IPCRouter {
    /// POST /analyze/assembly-fit — runs the 4-part industry-standard single-tab multi-part assembly fit-test suite.
    static func analyzeAssemblyFitEndpoint(_ request: IPCRequest) async -> IPCResponse {
        guard let store = await MainActor.run(body: { CADStore.shared }) else {
            return .error("AIcad store is not ready", status: 503)
        }
        let body = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
        let tabName = body["tab"] as? String
        let volTol = (body["interferenceToleranceMm3"] as? NSNumber)?.doubleValue ?? 0.05
        let coaxTol = (body["coaxialityRadialToleranceMm"] as? NSNumber)?.doubleValue ?? 0.15
        let showSheet = (body["showSheet"] as? Bool) ?? false

        let report: AssemblyFitTestReport? = await MainActor.run {
            Task {
                await store.runAssemblyFitTest(
                    tabName: tabName,
                    interferenceToleranceMm3: volTol,
                    coaxialityRadialToleranceMm: coaxTol,
                    appendChatSummary: false,
                    showSheet: showSheet
                )
            }
        }.value

        guard let report else {
            return .error("Active tab does not have at least 2 rendered assembly parts to fit-test.", status: 400)
        }
        return .json(report.jsonObject())
    }

    /// POST /repair/reconstruct-feature — measures a noisy scanned feature and generates clean hybrid OpenSCAD code.
    static func reconstructFeatureEndpoint(_ request: IPCRequest) async -> IPCResponse {
        guard let store = await MainActor.run(body: { CADStore.shared }) else {
            return .error("AIcad store is not ready", status: 503)
        }
        let body = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
        let featureType = ReconstructFeatureType.parse((body["featureType"] as? String) ?? (body["feature_type"] as? String))
        let tabName = body["tab"] as? String
        let axis = body["axis"] as? String
        let axialStart = (body["axialStartMm"] as? NSNumber)?.doubleValue ?? (body["axial_start"] as? NSNumber)?.doubleValue
        let axialEnd = (body["axialEndMm"] as? NSNumber)?.doubleValue ?? (body["axial_end"] as? NSNumber)?.doubleValue
        let sourceImport = (body["sourceImportPath"] as? String) ?? (body["source_import_path"] as? String)
        let standardID = (body["standard"] as? String) ?? (body["overrideStandard"] as? String)
        let useOEM = (body["useOEMDimensions"] as? Bool) ?? (body["use_oem"] as? Bool) ?? true
        let apply = (body["apply"] as? Bool) ?? false

        let result: FeatureReconstructionResult? = await MainActor.run {
            Task {
                await store.reconstructFeature(
                    featureType: featureType,
                    tabName: tabName,
                    axisOverride: axis,
                    axialStartMm: axialStart,
                    axialEndMm: axialEnd,
                    sourceImportPath: sourceImport,
                    overrideStandardID: standardID,
                    useOEMDimensions: useOEM,
                    applyToTab: apply
                )
            }
        }.value

        guard let result else {
            return .error("No rendered 3D mesh available on the requested tab for feature reconstruction.", status: 400)
        }
        var obj = result.jsonObject()
        obj["applied"] = apply
        return .json(obj)
    }
}

