import AVFoundation
import Combine

class AudioService: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = AudioService()
    
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var isPlaying: Bool = false
    @Published var isPaused: Bool = false
    @Published var currentTimeString: String = "00:00"
    
    var audioPlayer: AVAudioPlayer?
    private var timer: AnyCancellable?
    
    private override init() {
        super.init()
        configureAudioSession()
    }
    
    private func configureAudioSession() {
        do {
            // Set audio session category to playback
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            print("Audio session is configured and active")
        } catch {
            print("Failed to set audio session category. Error: \(error)")
        }
    }
    
    func playAudio(from data: Data) {
        do {
            audioPlayer = try AVAudioPlayer(data: data)
            audioPlayer?.delegate = self
            audioPlayer?.play()
            DispatchQueue.main.async {
                self.isPlaying = true
                self.isPaused = false
                self.currentTime = 0
                self.currentTimeString = "00:00"
                self.duration = self.audioPlayer?.duration ?? 0
            }
            startTimer()
        } catch {
            print("Failed to play audio: \(error.localizedDescription)")
        }
    }
    
    func pauseAudio() {
        audioPlayer?.pause()
        DispatchQueue.main.async {
            self.isPlaying = false
            self.isPaused = true
        }
        stopTimer()
    }

    func resumeAudio() {
        audioPlayer?.play()
        DispatchQueue.main.async {
            self.isPlaying = true
            self.isPaused = false
        }
        startTimer()
    }
    
    func stopAudio() {
        audioPlayer?.stop()
        audioPlayer?.currentTime = 0
        DispatchQueue.main.async {
            self.isPlaying = false
            self.isPaused = false
            self.currentTime = 0
            self.currentTimeString = self.formatTime(0)
        }
        stopTimer()
    }
    
    func seek(to time: Double) {
        guard let player = audioPlayer else {
            return
        }

        let clampedTime = max(0, min(time, player.duration))
        player.currentTime = clampedTime

        DispatchQueue.main.async {
            self.currentTime = clampedTime
            self.currentTimeString = self.formatTime(clampedTime)
            self.duration = player.duration
        }
    }
    
    private func startTimer() {
        timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            guard let self = self, let player = self.audioPlayer else { return }
            DispatchQueue.main.async {
                self.currentTime = player.currentTime
                self.currentTimeString = self.formatTime(player.currentTime)
            }
        }
    }
    
    private func stopTimer() {
        timer?.cancel()
    }
    
    public func formatTime(_ time: TimeInterval) -> String {
        let minutes = Int(time) / 60
        let seconds = Int(time) % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
    
    // AVAudioPlayerDelegate method
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        stopAudio()
        DispatchQueue.main.async {
            self.isPlaying = false
            self.isPaused = false
        }
    }
}
