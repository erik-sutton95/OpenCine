import OpenCineJNI

@_cdecl("Java_CheckedCallbacks_exercise")
public func exercise(_ env: UnsafeMutablePointer<JNIEnv?>, _ listener: jobject) -> jboolean {
    let fns = table(env)
    guard let type = fns.GetObjectClass!(env, listener),
        let event = instanceMethod(env, type, "event", "(IJ[J)V"),
        let chunk = instanceMethod(env, type, "chunk", "(J[B)Z"),
        let failed = instanceMethod(env, type, "failed", "(Ljava/lang/String;)V")
    else { return 0 }
    func deliver(_ offset: UInt64) -> Bool {
        [UInt8(42), 7].withUnsafeBytes {
            checkedJavaChunk(env, listener, chunk, offset: offset, bytes: $0)
        }
    }
    let values = javaLongArray(env, [42])
    guard !clearPendingJavaException(env), let values else { return 0 }
    defer { fns.DeleteLocalRef!(env, values) }
    var args = [jvalue(i: 0x4002), jvalue(j: 7), jvalue(l: values)]
    guard !checkedJavaVoid(env, listener, event, &args), !deliver(0), !checkedJavaMessage(env, listener, failed, "rejected") else { return 0 }
    // This allocation is larger than the JVM heap. No callback may see a partial chunk.
    let large = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 << 20, alignment: 1)
    defer { large.deallocate() }
    guard !checkedJavaChunk(env, listener, chunk, offset: 1, bytes: UnsafeRawBufferPointer(large)),
        !checkedJavaMessage(env, listener, failed, "rejected"),
        !deliver(1), deliver(2)
    else { return 0 }
    return 1
}
