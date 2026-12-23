import Foundation
import QuillCore
import Testing

@Suite("AudioPipeline")
struct AudioPipelineTests {
    @Test("finishCapture seals and drains tail marker exactly once while abortCapture drops all")
    func ringFinishVsAbort() {
        let ring = AudioRingBuffer(capacity: 8, maxSamplesPerFrame: 16)
        let headFrame: [Float] = [0.1, 0.2]
        let tailMarker: [Float] = [0.75, -0.75, 0.5]
        #expect(ring.writeFrame(samples: headFrame, sampleRate: 16_000, channelCount: 1))
        #expect(ring.writeFrame(samples: tailMarker, sampleRate: 16_000, channelCount: 1))

        let sealed = ring.sealForFinish()
        let drained = ring.drain(through: sealed.sealedWriteSeq, activeSessionEpoch: sealed.sessionEpoch)
        #expect(drained.count == 2)
        #expect(drained[1].samples == tailMarker)
        #expect(ring.readNext() == nil)
        let nextEpoch = ring.advanceSessionEpoch()
        #expect(nextEpoch == sealed.sessionEpoch + 1)

        #expect(ring.writeFrame(samples: tailMarker, sampleRate: 16_000, channelCount: 1))
        let abortedEpoch = ring.advanceSessionEpoch()
        #expect(!ring.writeFrame(
            samples: tailMarker,
            sampleRate: 16_000,
            channelCount: 1,
            sessionEpoch: sealed.sessionEpoch
        ))
        let afterAbort = ring.drain(activeSessionEpoch: abortedEpoch)
        #expect(afterAbort.isEmpty)
        #expect(ring.currentSessionEpoch == abortedEpoch)
    }

    @Test("full ring drops newest frame without corrupting unread consumer slots")
    func ringDropNewest() {
        let ring = AudioRingBuffer(capacity: 2, maxSamplesPerFrame: 4)
        #expect(ring.writeFrame(samples: [1, 1], sampleRate: 16_000, channelCount: 1))
        #expect(ring.writeFrame(samples: [2, 2], sampleRate: 16_000, channelCount: 1))
        #expect(!ring.writeFrame(samples: [9, 9], sampleRate: 16_000, channelCount: 1))
        #expect(ring.droppedNewFrames == 1)

        #expect(ring.readNext()?.samples == [1, 1])
        #expect(ring.readNext()?.samples == [2, 2])
        #expect(ring.readNext() == nil)
        #expect(!ring.writeFrame(samples: [], sampleRate: 16_000, channelCount: 1))
        #expect(!ring.writeFrame(samples: [1, 2, 3, 4, 5], sampleRate: 16_000, channelCount: 1))
        #expect(!ring.writeFrame(samples: [1], sampleRate: 0, channelCount: 1))
        let newEngine = ring.advanceEngineEpoch()
        #expect(newEngine == 2)
        #expect(ring.currentEngineEpoch == 2)
        #expect(ring.writeSequence == 2 && ring.readSequence == 2)
    }

    @Test("downmixer handles mono, stereo interleaved, and planar channels")
    func downmixer() {
        #expect(AudioDownmixer.toMono(interleaved: [], channelCount: 2).isEmpty)
        #expect(AudioDownmixer.toMono(interleaved: [0.5, -0.5], channelCount: 1) == [0.5, -0.5])
        #expect(AudioDownmixer.toMono(interleaved: [0.2, 0.6, 1.0, 0.0], channelCount: 2) == [0.4, 0.5])
        #expect(AudioDownmixer.toMono(interleaved: [0.2], channelCount: 2).isEmpty)

        #expect(AudioDownmixer.toMono(channels: []).isEmpty)
        #expect(AudioDownmixer.toMono(channels: [[0.3, 0.7]]) == [0.3, 0.7])
        #expect(AudioDownmixer.toMono(channels: [[0.2, 0.8], [0.6, 0.0]]) == [0.4, 0.4])
    }

    @Test("pointer downmixer handles planar and interleaved stereo without allocating")
    func pointerDownmixer() {
        var dest = [Float](repeating: 0, count: 2)
        let interleaved: [Float] = [0.2, 0.6, 1.0, 0.0]
        interleaved.withUnsafeBufferPointer { src in
            dest.withUnsafeMutableBufferPointer { dst in
                guard let sBase = src.baseAddress, let dBase = dst.baseAddress else { return }
                AudioDownmixer.downmixInterleaved(source: sBase, channelCount: 2, frameCount: 2, into: dBase)
            }
        }
        #expect(dest == [0.4, 0.5])
        [Float(0.25), 0.75].withUnsafeBufferPointer { src in
            dest.withUnsafeMutableBufferPointer { dst in
                guard let sBase = src.baseAddress, let dBase = dst.baseAddress else { return }
                AudioDownmixer.downmixInterleaved(source: sBase, channelCount: 1, frameCount: 2, into: dBase)
            }
        }
        #expect(dest == [0.25, 0.75])

        var ch0: [Float] = [0.2, 0.8]
        var ch1: [Float] = [0.6, 0.0]
        ch0.withUnsafeMutableBufferPointer { b0 in
            ch1.withUnsafeMutableBufferPointer { b1 in
                guard let p0 = b0.baseAddress, let p1 = b1.baseAddress else { return }
                var ptrs: [UnsafeMutablePointer<Float>] = [p0, p1]
                ptrs.withUnsafeMutableBufferPointer { pp in
                    dest.withUnsafeMutableBufferPointer { dst in
                        guard let pBase = pp.baseAddress, let dBase = dst.baseAddress else { return }
                        AudioDownmixer.downmixPlanar(channels: pBase, channelCount: 2, frameCount: 2, into: dBase)
                    }
                }
                var monoPtrs: [UnsafeMutablePointer<Float>] = [p0]
                monoPtrs.withUnsafeMutableBufferPointer { mp in
                    dest.withUnsafeMutableBufferPointer { dst in
                        guard let mBase = mp.baseAddress, let dBase = dst.baseAddress else { return }
                        AudioDownmixer.downmixPlanar(channels: mBase, channelCount: 1, frameCount: 2, into: dBase)
                    }
                }
            }
        }
        #expect(dest == [0.2, 0.8])
    }

    @Test("resampler preserves phase across chunks and handles sample rate changes")
    func resampler() {
        var resampler = LinearPCMResampler(targetSampleRate: 16_000)
        #expect(resampler.process(samples: [], sampleRate: 48_000, engineEpoch: 1).isEmpty)

        let chunk48 = (0..<480).map { Float(sin(2.0 * .pi * 440.0 * Double($0) / 48_000.0)) * 0.5 }
        let out1 = resampler.process(samples: chunk48, sampleRate: 48_000, engineEpoch: 1)
        #expect(out1.count >= 158 && out1.count <= 162)

        let chunk16 = (0..<160).map { Float(sin(2.0 * .pi * 440.0 * Double($0) / 16_000.0)) * 0.5 }
        let out2 = resampler.process(samples: chunk16, sampleRate: 16_000, engineEpoch: 2)
        #expect(out2.count >= 158 && out2.count <= 162)
        let tail = resampler.flushTail()
        #expect(!tail.isEmpty)
        #expect(resampler.flushTail().isEmpty)
    }

    @Test("PCM accumulator reserves 44B WAV header and enforces speech gate")
    func pcmAccumulatorAndWAV() {
        var acc = PCMBufferAccumulator(speechRMSFloor: 0.01, reservedBytes: 64_000)
        let silence = [Int16](repeating: 0, count: 3_200)
        acc.append(samples: silence)
        #expect(!acc.passesSpeechGate)
        #expect(acc.pcmData.count == 6_400)

        let speech = [Int16](repeating: 8_000, count: 3_200)
        acc.append(samples: speech)
        #expect(acc.passesSpeechGate)
        #expect(acc.usableSpeechDurationMs == 200.0)

        let wav = acc.finalizedWAVData()
        #expect(wav.count == 44 + 12_800)
        #expect(String(bytes: wav[0..<4], encoding: .utf8) == "RIFF")
        #expect(String(bytes: wav[8..<12], encoding: .utf8) == "WAVE")
        #expect(String(bytes: wav[36..<40], encoding: .utf8) == "data")

        var enc = PCMBufferAccumulator(speechRMSFloor: 0.01, reservedBytes: 128)
        enc.appendEncoded(bytes: [0x00, 0x20, 0x00, 0x20], rms: 0.25, sampleCount: 2)
        let owned = enc.consumeFinalizedWAVData()
        #expect(owned.count == 48 && enc.pcmByteCount == 0)
    }

    @Test("spectrum analyzer tracks active sine wave and triggers 400ms dead-mic alert")
    func spectrumAndDeadMic() {
        let analyzer = SpeechSpectrumAnalyzer()
        #expect(analyzer.analyze(samples: [], sampleRate: 16_000) == .silence)

        let sine = (0..<1_024).map { Float(sin(2.0 * .pi * 1_000.0 * Double($0) / 16_000.0)) * 0.6 }
        let liveFrame = analyzer.analyze(samples: sine, sampleRate: 16_000)
        #expect(liveFrame.bands.count == 7)
        #expect(liveFrame.level > 0.2)
        #expect(liveFrame.isAudioAlive)

        let zeros = [Float](repeating: 0, count: 3_200)
        let frame1 = analyzer.analyze(samples: zeros, sampleRate: 16_000)
        #expect(frame1.isAudioAlive)
        let frame2 = analyzer.analyze(samples: zeros, sampleRate: 16_000)
        #expect(!frame2.isAudioAlive)

        analyzer.reset()
        let recovered = analyzer.analyze(samples: sine, sampleRate: 16_000)
        #expect(recovered.isAudioAlive)
    }

    @Test("spectrum analyzer handles low and standard sample rates without crashing", arguments: [
        8_000.0, 11_025.0, 16_000.0, 44_100.0, 48_000.0
    ])
    func spectrumLowAndHighSampleRates(sampleRate: Double) {
        let analyzer = SpeechSpectrumAnalyzer()
        let sine = (0..<1_024).map { Float(sin(2.0 * .pi * 440.0 * Double($0) / sampleRate)) * 0.5 }
        let frame = analyzer.analyze(samples: sine, sampleRate: sampleRate)
        #expect(frame.bands.count == 7)
        #expect(frame.bands.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
        if sampleRate == 8_000.0 {
            #expect(frame.bands[6] == 0)
        }
        #expect(analyzer.analyze(samples: sine, sampleRate: .nan) == .silence)
        #expect(analyzer.analyze(samples: sine, sampleRate: .infinity) == .silence)
    }

    @Test("SpeechGateEvaluator rejects silent quick double-taps and clicks while admitting real speech")
    func speechGateEvaluator() {
        #expect(!SpeechGateEvaluator.passes(hadContinuousSpeech: false, usableSpeechDurationMs: 0, peakRMS: 0))
        #expect(!SpeechGateEvaluator.passes(hadContinuousSpeech: false, usableSpeechDurationMs: 60, peakRMS: 0.12))
        #expect(!SpeechGateEvaluator.passes(hadContinuousSpeech: false, usableSpeechDurationMs: 220, peakRMS: 0.008))
        #expect(!SpeechGateEvaluator.passes(hadContinuousSpeech: true, usableSpeechDurationMs: 120, peakRMS: 0.01))
        #expect(!SpeechGateEvaluator.passes(hadContinuousSpeech: true, usableSpeechDurationMs: .nan, peakRMS: 0.1))
        #expect(!SpeechGateEvaluator.passes(hadContinuousSpeech: true, usableSpeechDurationMs: 240, peakRMS: .infinity))

        #expect(SpeechGateEvaluator.passes(hadContinuousSpeech: true, usableSpeechDurationMs: 180, peakRMS: 0.007))
        #expect(SpeechGateEvaluator.passes(hadContinuousSpeech: false, usableSpeechDurationMs: 200, peakRMS: 0.025))
    }

    @Test("SpeechEndpointDetector keeps quiet male Bluetooth speech alive during streaming text pauses")
    func endpointDetectorQuietBluetoothSpeech() {
        var quietVoice = SpeechEndpointDetector()
        let maleBLE = AudioSpectrumFrame(
            bands: [0.41, 0.35, 0.44, 0.08, 0.06, 0.0, 0.0],
            level: 0.44,
            isAudioAlive: true
        )
        quietVoice.recordStreamingText("测试蓝牙轻声说话", at: 1.0)
        for idx in 11...55 {
            let stopped = quietVoice.ingest(
                frame: maleBLE,
                at: Double(idx) * 0.1,
                isStreamingMode: true,
                thresholdSeconds: 3.0
            )
            #expect(!stopped)
        }
    }

    private static func makeTone(freqHz: Double, amplitude: Float, count: Int = 320, dc: Float = 0) -> [Float] {
        (0..<count).map { idx in
            dc + amplitude * Float(sin(2.0 * .pi * freqHz * Double(idx) / 16_000.0))
        }
    }

    @Test("AudioLoudnessNormalizer boosts quiet speech, attenuates hot mics, holds steady on noise, and soft-limits")
    func loudnessNormalizerQuietHotAndNoise() {
        var quietNorm = AudioLoudnessNormalizer()
        #expect(quietNorm.process(samples: [], sampleRate: 16_000).samples.isEmpty)
        #expect(quietNorm.process(samples: [0.1], sampleRate: 0).postRMS == 0)
        quietNorm.seedInitialGainIfUnadapted(2.0)
        #expect(quietNorm.currentGain == 2.0)

        let quietFloor = Self.makeTone(freqHz: 250, amplitude: 0.0005, dc: 0.02)
        for _ in 0..<8 { _ = quietNorm.process(samples: quietFloor, sampleRate: 16_000) }
        #expect(!quietNorm.hasAdaptedSpeech && quietNorm.currentGain == 2.0)

        let quietSpeech = Self.makeTone(freqHz: 440, amplitude: 0.006)
        var lastQuiet = NormalizedAudioFrame(samples: [], postRMS: 0, isSpeech: false)
        for _ in 0..<45 { lastQuiet = quietNorm.process(samples: quietSpeech, sampleRate: 16_000) }
        #expect(quietNorm.hasAdaptedSpeech && lastQuiet.isSpeech && quietNorm.currentGain > 10.0)
        #expect(lastQuiet.postRMS > 0.08 && lastQuiet.postRMS < 0.25)
        quietNorm.seedInitialGainIfUnadapted(1.0)
        #expect(quietNorm.currentGain > 10.0)

        // Prolonged pause after high boost smoothly engages gentle pause attenuation without hard gating.
        for _ in 0..<30 { _ = quietNorm.process(samples: quietFloor, sampleRate: 16_000) }
        #expect(quietNorm.expanderGain < 0.5)
        let resumed = quietNorm.process(samples: quietSpeech, sampleRate: 16_000)
        #expect(resumed.samples.allSatisfy { abs($0) <= 0.96 })

        var hotNorm = AudioLoudnessNormalizer()
        let hotSpeech = Self.makeTone(freqHz: 440, amplitude: 0.65)
        var lastHot = NormalizedAudioFrame(samples: [], postRMS: 0, isSpeech: false)
        for _ in 0..<30 { lastHot = hotNorm.process(samples: hotSpeech, sampleRate: 16_000) }
        #expect(hotNorm.currentGain < 0.55 && lastHot.postRMS < 0.25)
        #expect(lastHot.samples.allSatisfy { abs($0) <= 0.96 })

        #expect(AudioLoudnessNormalizer.softLimit(0.5) == 0.5)
        let posLim = AudioLoudnessNormalizer.softLimit(1.5)
        let negLim = AudioLoudnessNormalizer.softLimit(-1.5)
        #expect(posLim > 0.84 && posLim < 0.96 && negLim < -0.84 && negLim > -0.96)
        hotNorm.reset(initialGain: 3.0)
        #expect(hotNorm.currentGain == 3.0 && !hotNorm.hasAdaptedSpeech)
    }
}
