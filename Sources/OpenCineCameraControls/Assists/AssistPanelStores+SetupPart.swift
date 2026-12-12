#if os(iOS)
    import Foundation
    import MonitorPresentation
    import OpenCineAppKit

    extension AssistPanelStores {
        /// What a monitor preset keeps of the panels: each scope's options, size and places, the
        /// audio, ND and traffic-lights meters and the false colour key's places.
        struct SetupPanels: Codable {
            var waveform: MonitorWaveformOptions
            var parade: MonitorParadeOptions
            var vectorscope: MonitorVectorscopeOptions
            var histogram: MonitorHistogramOptions
            var audio: MonitorAudioOptions
            var reference: MonitorFalseColorReferencePositions
            var nd: MonitorNDOptions
            var trafficLights: MonitorTrafficLightsOptions
        }

        /// The panels as a monitor preset part. Applying it drops any place dragged this session,
        /// so each panel opens where the preset put it.
        public var setupPart: MonitorSetupPart {
            .codable(MonitorSetupPartKeys.panels, capture: { [self] in panels }, apply: { [self] in restore($0) })
        }

        var panels: SetupPanels {
            SetupPanels(waveform: waveform.options, parade: parade.options, vectorscope: vectorscope.options,
                histogram: histogram.options, audio: audio.options, reference: reference.positions,
                nd: MonitorNDOptions(scale: nd.scale, position: nd.position, positionPortrait: nd.positionPortrait,
                    notation: nd.notation),
                trafficLights: MonitorTrafficLightsOptions(compensation: trafficLights.compensation,
                    scale: trafficLights.scale, position: trafficLights.position,
                    positionPortrait: trafficLights.positionPortrait))
        }

        func restore(_ saved: SetupPanels) {
            waveform.options = saved.waveform
            parade.options = saved.parade
            vectorscope.options = saved.vectorscope
            histogram.options = saved.histogram
            for slot in [MonitorScopeCanvasSlot.landscape, .portrait] {
                waveform.cancelDrag(slot: slot); parade.cancelDrag(slot: slot)
                vectorscope.cancelDrag(slot: slot); histogram.cancelDrag(slot: slot)
            }
            audio.options = saved.audio; audio.persist()
            reference.positions = saved.reference; reference.persist()
            nd.scale = saved.nd.scale; nd.notation = saved.nd.notation ?? .factor
            nd.position = saved.nd.position; nd.positionPortrait = saved.nd.positionPortrait
            nd.persist()
            trafficLights.compensation = saved.trafficLights.compensation
            trafficLights.scale = saved.trafficLights.scale
            trafficLights.position = saved.trafficLights.position
            trafficLights.positionPortrait = saved.trafficLights.positionPortrait
            trafficLights.persist()
        }
    }
#endif
