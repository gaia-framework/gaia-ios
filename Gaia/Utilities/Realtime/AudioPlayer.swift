import AVFoundation

class AudioPlayer {
    private let audioEngine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private var sampleRate: Double = 24000
    
    init() {
        setupAudioEngine()
    }
    
    private func setupAudioEngine() {
        let audioFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) // Ensure consistent format
        
        audioEngine.attach(playerNode)
        guard let format = audioFormat else {
            print("[AudioPlayer] Failed to create AVAudioFormat")
            return
        }
        audioEngine.connect(playerNode, to: audioEngine.mainMixerNode, format: format)
        
        do {
            try audioEngine.start()
            print("[AudioPlayer] Audio engine started successfully.")
        } catch {
            print("[AudioPlayer] Failed to start audio engine: \(error.localizedDescription)")
        }
    }
    
    func playAudioFromBase64(_ base64Audio: String) {
        guard let pcm16Array = decodeBase64ToPCM16(base64Audio) else { return }
        let float32Array = convertPCM16ToFloat32(pcm16Array)
        playPCM(float32Array)
    }
    
    private func decodeBase64ToPCM16(_ base64Audio: String) -> [Int16]? {
        guard let data = Data(base64Encoded: base64Audio) else {
            print("[AudioPlayer] Failed to decode Base64 string.")
            return nil
        }
        let pcm16Array = data.withUnsafeBytes {
            Array(UnsafeBufferPointer<Int16>(start: $0.baseAddress!.assumingMemoryBound(to: Int16.self), count: data.count / MemoryLayout<Int16>.size))
        }
        return pcm16Array
    }
    
    private func convertPCM16ToFloat32(_ pcm16Array: [Int16]) -> [Float] {
        return pcm16Array.map { Float($0) / 32768.0 }
    }
    
    func playPCM(_ float32Array: [Float]) {
        let format = playerNode.outputFormat(forBus: 0)
        
        // Safely initialize AVAudioPCMBuffer
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(float32Array.count)) else {
            print("[AudioPlayer] Failed to create AVAudioPCMBuffer")
            return
        }
        
        buffer.frameLength = AVAudioFrameCount(float32Array.count)
        guard let channelData = buffer.floatChannelData else {
            print("[AudioPlayer] No channel data available.")
            return
        }
        
        for i in 0..<float32Array.count {
            channelData[0][i] = float32Array[i]
        }
        
        playerNode.scheduleBuffer(buffer, at: nil) {
            print("[AudioPlayer] Finished playing buffer.")
        }
        
        if !playerNode.isPlaying {
            playerNode.play()
        }
    }
    
    func clear() {
        playerNode.stop()
        playerNode.reset()
        print("[AudioPlayer] Audio playback stopped and node reset.")
    }
    
    func stop() {
        playerNode.stop()
        audioEngine.stop()
        audioEngine.reset()
        print("[AudioPlayer] Audio playback stopped and audio engine reset.")
    }
}
