import Foundation
import AudioToolbox
import Darwin


// Playback is a local UI feature. Agents always get the original encoded file.
#if LOCAL_HTTP
enum MediaAudio {
    private static let rate = 16000
    static func playback(_ url:URL,start:Int,token:RequestState) throws -> (Object,Object) {
        let seconds = 90
        let (pcm,length,more) = try samples(url,start:start,seconds:seconds,token:token)
        var metadata:Object = ["start_seconds":start,"duration_seconds":length]
        if more { metadata["next_start_seconds"] = start + seconds }
        return (metadata,["type":"audio","mimeType":"audio/wav","data":wave(pcm).base64EncodedString()])
    }

    // Decode at most one segment plus one lookahead frame. Even a small Opus
    // file can represent hours of silence. Never allocate from its duration.
    private static func samples(_ url:URL,start:Int,seconds:Int,token:RequestState) throws -> (Data,Int,Bool) {
        let unsupported = Failure("This audio format couldn’t be decoded on this Mac.")
        var file:ExtAudioFileRef?
        guard ExtAudioFileOpenURL(url as CFURL,&file) == noErr, let file else { throw unsupported }
        defer { ExtAudioFileDispose(file) }
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue:format))
        guard ExtAudioFileGetProperty(file,kExtAudioFileProperty_FileDataFormat,&size,&format) == noErr,
              (8000...192000).contains(format.mSampleRate), (1...2).contains(format.mChannelsPerFrame) else { throw unsupported }
        var frames:Int64 = 0
        size = UInt32(MemoryLayout.size(ofValue:frames))
        _ = ExtAudioFileGetProperty(file,kExtAudioFileProperty_FileLengthFrames,&size,&frames)
        var output = AudioStreamBasicDescription(mSampleRate:Double(rate),mFormatID:kAudioFormatLinearPCM,
            mFormatFlags:kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,mBytesPerPacket:2,
            mFramesPerPacket:1,mBytesPerFrame:2,mChannelsPerFrame:1,mBitsPerChannel:16,mReserved:0)
        guard ExtAudioFileSetProperty(file,kExtAudioFileProperty_ClientDataFormat,
              UInt32(MemoryLayout.size(ofValue:output)),&output) == noErr else { throw unsupported }
        let first = Int64(Double(start)*format.mSampleRate)
        guard start == 0 || ((frames <= 0 || first < frames) && ExtAudioFileSeek(file,first) == noErr) else {
            throw Failure("Can’t seek to that time. Start at zero or use next_start_seconds.")
        }
        let limit = seconds*rate
        var pcm = Data(count:(limit+1)*2)
        var count = 0
        try pcm.withUnsafeMutableBytes { (bytes:UnsafeMutableRawBufferPointer) in
            while count <= limit {
                guard !token.cancelled else { throw Failure("Cancelled.") }
                var amount = UInt32(min(8192,limit+1-count))
                var list = AudioBufferList(mNumberBuffers:1,mBuffers:AudioBuffer(mNumberChannels:1,
                    mDataByteSize:amount*2,mData:bytes.baseAddress!.advanced(by:count*2)))
                guard ExtAudioFileRead(file,&amount,&list) == noErr else { throw unsupported }
                if amount == 0 { break }
                count += Int(amount)
            }
        }
        guard count > 0 else { throw Failure("No audio at this position. Check start_seconds.") }
        pcm.count = min(count,limit)*2
        let total = frames > 0 ? Int(ceil(Double(frames)/format.mSampleRate)) : 0
        return (pcm,max(total,start+(count+rate-1)/rate),count > limit)
    }

    private static func wave(_ samples:Data) -> Data {
        var data = Data()
        func word(_ value:Int) {
            var n = UInt32(value).littleEndian
            withUnsafeBytes(of:&n) { data.append(contentsOf:$0) }
        }
        data.append(contentsOf:"RIFF".utf8)
        word(36+samples.count)
        data.append(contentsOf:"WAVEfmt ".utf8)
        word(16); word(0x00010001); word(rate); word(rate*2); word(0x00100002)
        data.append(contentsOf:"data".utf8); word(samples.count)
        data.append(samples)
        return data
    }
}
#endif
