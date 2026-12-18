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
}
