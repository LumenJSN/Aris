//
//  ArisMCPWebFetch.swift
//  aris-agent
//
//  The one way the MCP sign-in and the service icons reach the web: a request through ArisNoStore (nothing cached,
//  no cookies, no credentials kept), at most `maxBytes` back, a time limit, and no redirect except to the same https
//  host (a redirect elsewhere would carry a code, a token or a client secret to someone else). Blocks its caller (the
//  settings route's own queue, never the agent's server queue). The tests swap in a fake.
//

import Foundation

struct ArisMCPWebReply: Equatable {
    let status: Int
    /// Header names lowercased.
    let headers: [String: String]
    let body: Data
}

protocol ArisMCPWebFetching: AnyObject {
    func fetch(_ request: URLRequest, maxBytes: Int) -> Result<ArisMCPWebReply, ArisMCPWhy>
}

final class ArisMCPLiveFetch: NSObject, ArisMCPWebFetching, URLSessionDataDelegate {
    static let timeout: TimeInterval = 30

    private final class Pending {
        var data = Data()
        var response: HTTPURLResponse?
        var error: String?
        let maxBytes: Int
        let done = DispatchSemaphore(value: 0)
        init(maxBytes: Int) { self.maxBytes = maxBytes }
    }

    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]
    private lazy var session: URLSession = {
        let configuration = ArisNoStore.configuration()
        configuration.timeoutIntervalForRequest = Self.timeout
        configuration.timeoutIntervalForResource = Self.timeout * 2
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    func fetch(_ request: URLRequest, maxBytes: Int) -> Result<ArisMCPWebReply, ArisMCPWhy> {
        var request = request
        request.timeoutInterval = min(request.timeoutInterval, Self.timeout)
        let limit = request.timeoutInterval
        request.setValue("Aris", forHTTPHeaderField: "User-Agent")
        let task = session.dataTask(with: request)
        let waiting = Pending(maxBytes: maxBytes)
        lock.withLock { pending[task.taskIdentifier] = waiting }
        task.resume()
        if waiting.done.wait(timeout: .now() + limit * 2 + 1) == .timedOut {
            task.cancel()
            lock.withLock { pending[task.taskIdentifier] = nil }
            return .failure(ArisMCPWhy("the service didn't answer in time"))
        }
        if let error = waiting.error { return .failure(ArisMCPWhy(error)) }
        guard let response = waiting.response else { return .failure(ArisMCPWhy("the service sent no answer")) }
        var headers: [String: String] = [:]
        for (name, value) in response.allHeaderFields {
            if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
        }
        return .success(ArisMCPWebReply(status: response.statusCode, headers: headers, body: waiting.data))
    }

    private func take(_ task: URLSessionTask) -> Pending? { lock.withLock { pending[task.taskIdentifier] } }

    /// Only to the same https host; anything else ends the request where it is (its 3xx is the answer).
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let from = task.originalRequest?.url
        let to = request.url
        let same = to?.scheme?.lowercased() == "https" && from?.host?.lowercased() == to?.host?.lowercased() && from?.port == to?.port
        completionHandler(same ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        take(dataTask)?.response = response as? HTTPURLResponse
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let waiting = take(dataTask) else { return }
        waiting.data.append(data)
        if waiting.data.count > waiting.maxBytes {
            waiting.error = "the service's answer was too large"
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let waiting = lock.withLock({ pending.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let error, waiting.error == nil { waiting.error = "couldn't reach the service: \(error.localizedDescription)" }
        waiting.done.signal()
    }
}
