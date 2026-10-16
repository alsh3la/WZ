//
//  WiFiServer.swift
//  Grim
//
//  Created by rs on 16/10/2026.
//


import Foundation
import Network
import Combine
import UIKit

final class WiFiServer: ObservableObject {
    static let shared = WiFiServer()
    private var listener: NWListener?
    private let port: NWEndpoint.Port = 8080
    /// Drives the Start/Stop toggle. True from the moment the person turns it on until they
    /// turn it off (or the listener fails, in which case `lastError` explains why).
    @Published var isRunning = false
    @Published private(set) var lastError: String?

    private init() {
        // iOS tears listeners down while the app is suspended: rebind when we come back.
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            guard let self, self.isRunning else { return }
            self.listener?.cancel()
            self.listener = nil
            self.startListener()
        }
    }

    /// Address to type into a browser on the same Wi-Fi network (nil when not on Wi-Fi).
    var urlString: String? {
        getIPAddress().map { "http://\($0):\(port.rawValue)" }
    }
    
    // MARK: - IP Address Helper
    func getIPAddress() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        
        guard getifaddrs(&ifaddr) == 0 else { return nil }
        defer { freeifaddrs(ifaddr) }
        
        var ptr = ifaddr
        while ptr != nil {
            defer { ptr = ptr?.pointee.ifa_next }
            
            let interface = ptr?.pointee
            let addrFamily = interface?.ifa_addr.pointee.sa_family
            
            // Check for IPv4 only (AF_INET)
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: interface!.ifa_name)
                // 'en0' is the standard WiFi interface on iPhone
                if name == "en0" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(interface!.ifa_addr, socklen_t(interface!.ifa_addr.pointee.sa_len),
                                &hostname, socklen_t(hostname.count),
                                nil, socklen_t(0), NI_NUMERICHOST)
                    address = String(cString: hostname)
                }
            }
        }
        return address
    }
    
    // MARK: - Server Lifecycle
    func start() {
        guard !isRunning else { return }
        lastError = nil
        isRunning = true
        startListener()
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
    }

    func setRunning(_ on: Bool) { on ? start() : stop() }

    private func startListener() {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: port)
            l.stateUpdateHandler = { [weak self, weak l] state in
                guard case .failed(let error) = state else { return }
                DispatchQueue.main.async {
                    guard let self, let l, self.listener === l else { return }
                    l.cancel()
                    self.listener = nil
                    self.isRunning = false
                    self.lastError = error.localizedDescription
                }
            }
            l.newConnectionHandler = { [weak self] connection in self?.handleConnection(connection) }
            l.start(queue: .global())
            listener = l
        } catch {
            isRunning = false
            lastError = error.localizedDescription
        }
    }
    
    // MARK: - Connection Handling
    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: .global())
        readHeader(from: connection)
    }
    
    // 1. Read Headers First
    private func readHeader(from connection: NWConnection, accumulatedData: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] (data, context, isComplete, error) in
            guard let self = self, let data = data, !data.isEmpty, error == nil else { connection.cancel(); return }
            
            var currentData = accumulatedData
            currentData.append(data)
            
            // Check for Double Newline (End of Headers)
            if let range = currentData.range(of: Data([0x0D, 0x0A, 0x0D, 0x0A])) {
                let headerData = currentData.subdata(in: 0..<range.lowerBound)
                let bodyStartData = currentData.subdata(in: range.upperBound..<currentData.count)
                
                self.processHeader(headerData: headerData, bodyStartData: bodyStartData, connection: connection)
            } else {
                // Not enough data yet, keep reading
                self.readHeader(from: connection, accumulatedData: currentData)
            }
        }
    }
    
    // 2. Process Request
    private func processHeader(headerData: Data, bodyStartData: Data, connection: NWConnection) {
        guard let headerString = String(data: headerData, encoding: .utf8) else { connection.cancel(); return }
        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { connection.cancel(); return }
        let parts = requestLine.components(separatedBy: " ")
        guard parts.count >= 2 else { connection.cancel(); return }
        
        let method = parts[0]
        let path = parts[1]
        
        if method == "POST" && path.hasPrefix("/upload") {
            // --- UPLOAD LOGIC ---
            var filename = "upload.bin"
            if let nameRange = path.range(of: "name=") {
                filename = String(path[nameRange.upperBound...]).removingPercentEncoding ?? "upload.bin"
            }
            filename = Self.safeName(filename, fallback: "upload.bin")
            
            // Get Content-Length
            var contentLength = 0
            for line in lines {
                if line.lowercased().hasPrefix("content-length:") {
                    let valStr = line.components(separatedBy: ":")[1].trimmingCharacters(in: .whitespaces)
                    contentLength = Int(valStr) ?? 0
                }
            }
            
            if contentLength > 0 {
                receiveFileBody(connection: connection, filename: filename, contentLength: contentLength, currentBytes: bodyStartData.count, initialData: bodyStartData)
            } else {
                sendResponse(text: "Invalid Content-Length", code: 400, connection: connection)
            }
            
        } else if method == "GET" {
            // --- DOWNLOAD/VIEW LOGIC ---
            if path == "/" || path == "/index.html" {
                sendResponse(html: generateHTML(), connection: connection)
            } else if path.hasPrefix("/download/") {
                let fileName = Self.safeName(path.replacingOccurrences(of: "/download/", with: "").removingPercentEncoding ?? "", fallback: "")
                sendFile(named: fileName, connection: connection)
            } else {
                sendResponse(text: "Not Found", code: 404, connection: connection)
            }
        }
    }
    
    // 3. Loop to Receive File Body
    private func receiveFileBody(connection: NWConnection, filename: String, contentLength: Int, currentBytes: Int, initialData: Data) {
        // Save chunk
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dest = docs.appendingPathComponent(filename)
        
        if currentBytes == initialData.count {
            // First chunk: Overwrite file
            try? initialData.write(to: dest)
        } else {
            // Subsequent chunks: Append
            if let fileHandle = try? FileHandle(forWritingTo: dest) {
                fileHandle.seekToEndOfFile()
                fileHandle.write(initialData) // 'initialData' here is actually the new chunk in recursion
                fileHandle.closeFile()
            }
        }
        
        // Check if finished
        if currentBytes >= contentLength {
            DispatchQueue.main.async { NotificationCenter.default.post(name: NSNotification.Name("FileDownloaded"), object: nil) }
            sendResponse(text: "Upload Complete", connection: connection)
            return
        }
        
        // Read Next Chunk
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] (data, context, isComplete, error) in
            guard let self = self, let data = data, !data.isEmpty, error == nil else {
                print("Upload interrupted or error: \(String(describing: error))")
                connection.cancel()
                return
            }
            
            // Recurse
            self.receiveFileBody(connection: connection, filename: filename, contentLength: contentLength, currentBytes: currentBytes + data.count, initialData: data)
        }
    }
    
    /// Last path component only, so "../" can't escape the Documents folder.
    private static func safeName(_ raw: String, fallback: String) -> String {
        let name = (raw as NSString).lastPathComponent
        return (name.isEmpty || name == "." || name == "..") ? fallback : name
    }

    // MARK: - Response Helpers
    private func sendFile(named: String, connection: NWConnection) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let fileURL = docs.appendingPathComponent(named)
        
        if let data = try? Data(contentsOf: fileURL) {
            let header = "HTTP/1.1 200 OK\r\nContent-Length: \(data.count)\r\nContent-Disposition: attachment; filename=\"\(named)\"\r\n\r\n"
            connection.send(content: header.data(using: .utf8), completion: .contentProcessed({ _ in
                connection.send(content: data, completion: .contentProcessed({ _ in connection.cancel() }))
            }))
        } else {
            sendResponse(text: "404 Not Found", code: 404, connection: connection)
        }
    }
    
    private func sendResponse(html: String, connection: NWConnection) {
        let header = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(html.utf8.count)\r\n\r\n"
        connection.send(content: (header + html).data(using: .utf8), completion: .contentProcessed({ _ in connection.cancel() }))
    }
    
    private func sendResponse(text: String, code: Int = 200, connection: NWConnection) {
        let header = "HTTP/1.1 \(code) OK\r\nContent-Length: \(text.utf8.count)\r\n\r\n"
        connection.send(content: (header + text).data(using: .utf8), completion: .contentProcessed({ _ in connection.cancel() }))
    }
    
    // MARK: - HTML Dashboard
    private func generateHTML() -> String {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let files = (try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: [.creationDateKey]))?
            .sorted(by: {
                let date1 = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date.distantPast
                let date2 = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date.distantPast
                return date1 > date2
            }) ?? []
        
        var listHTML = ""
        for file in files {
            let name = file.lastPathComponent
            if name.hasPrefix(".") { continue }
            let safeName = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
            listHTML += "<li class='file-item'><span>\(name)</span><a href='/download/\(safeName)' class='btn'>Download</a></li>"
        }
        
        return """
            <!DOCTYPE html>
            <html>
            <head>
                <title>WiFi Sync</title>
                <meta name="viewport" content="width=device-width, initial-scale=1">
                <style>
                    :root { --accent: #A469FF; --bg: #121212; --card: #1E1E1E; --text: #E0E0E0; --green: #4CAF50; }
                    body { background: var(--bg); color: var(--text); font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif; max-width: 800px; margin: 0 auto; padding: 20px; line-height: 1.5; }
                    h1 { color: var(--accent); text-align: center; margin-bottom: 30px; }
                    
                    /* Upload Area */
                    .upload-box { background: var(--card); border: 2px dashed #444; padding: 40px 20px; text-align: center; border-radius: 16px; transition: all 0.3s ease; position: relative; overflow: hidden; }
                    .upload-box.dragover { border-color: var(--accent); background: #252525; transform: scale(1.01); }
                    
                    /* Buttons */
                    .btn-select { background: #333; color: white; border: 1px solid #555; padding: 12px 24px; border-radius: 8px; cursor: pointer; display: inline-block; margin-top: 15px; font-weight: 500; transition: 0.2s; }
                    .btn-select:hover { background: #444; border-color: #666; }
                    input[type="file"] { display: none; }
                    
                    /* Progress Bar */
                    #progressContainer { margin-top: 25px; display: none; text-align: left; }
                    .progress-bg { background: #333; height: 8px; border-radius: 4px; overflow: hidden; margin-top: 8px; }
                    .progress-fill { background: var(--accent); height: 100%; width: 0%; transition: width 0.1s linear; border-radius: 4px; }
                    #statusText { font-size: 14px; color: #aaa; display: flex; justify-content: space-between; }
                    
                    /* File List */
                    h2 { margin-top: 40px; font-size: 1.2rem; color: #888; border-bottom: 1px solid #333; padding-bottom: 10px; }
                    ul { list-style: none; padding: 0; }
                    .file-item { background: var(--card); padding: 15px 20px; margin-bottom: 12px; border-radius: 10px; display: flex; justify-content: space-between; align-items: center; border: 1px solid #333; transition: transform 0.2s; }
                    .file-item:hover { border-color: #555; }
                    
                    /* New File Animation & Badge */
                    @keyframes slideIn { from { opacity: 0; transform: translateY(-10px); } to { opacity: 1; transform: translateY(0); } }
                    .new-file { animation: slideIn 0.5s ease-out; }
                    
                    .badge-new {
                        background-color: var(--green);
                        color: white;
                        font-size: 10px;
                        padding: 2px 6px;
                        border-radius: 4px;
                        margin-left: 10px;
                        text-transform: uppercase;
                        font-weight: bold;
                        display: inline-block;
                        vertical-align: middle;
                    }
                    
                    .btn { background: var(--accent); color: white; text-decoration: none; padding: 8px 16px; border-radius: 6px; font-size: 14px; font-weight: 500; transition: background 0.2s; }
                    .btn:hover { filter: brightness(1.1); }
                </style>
            </head>
            <body>
                <h1>WiFi Sync</h1>
                
                <div class="upload-box" id="dropZone">
                    <h3>Drag & Drop files here</h3>
                    <p style="color: #777; font-size: 0.9em;">or click below to browse</p>
                    
                    <label for="fileInput" class="btn-select">Select File</label>
                    <input type="file" id="fileInput" onchange="handleFiles(this.files)">
                    
                    <div id="progressContainer">
                        <div id="statusText">
                            <span id="fileName">Uploading...</span>
                            <span id="percent">0%</span>
                        </div>
                        <div class="progress-bg">
                            <div class="progress-fill" id="progressBar"></div>
                        </div>
                    </div>
                </div>
                
                <h2>Available Files</h2>
                <ul id="fileList">\(listHTML)</ul>
                
                <script>
                    const dropZone = document.getElementById('dropZone');
                    const progressContainer = document.getElementById('progressContainer');
                    const progressBar = document.getElementById('progressBar');
                    const percentLabel = document.getElementById('percent');
                    const fileNameLabel = document.getElementById('fileName');
                    
                    dropZone.addEventListener('dragover', e => { e.preventDefault(); dropZone.classList.add('dragover'); });
                    dropZone.addEventListener('dragleave', e => { dropZone.classList.remove('dragover'); });
                    dropZone.addEventListener('drop', e => {
                        e.preventDefault();
                        dropZone.classList.remove('dragover');
                        handleFiles(e.dataTransfer.files);
                    });
                    
                    function handleFiles(files) {
                        if(files.length > 0) uploadFile(files[0]);
                    }
                    
                    function uploadFile(file) {
                        progressContainer.style.display = 'block';
                        progressBar.style.width = '0%';
                        progressBar.style.backgroundColor = 'var(--accent)';
                        percentLabel.innerText = '0%';
                        fileNameLabel.innerText = 'Uploading ' + file.name + '...';
                        
                        let xhr = new XMLHttpRequest();
                        xhr.open("POST", "/upload?name=" + encodeURIComponent(file.name));
                        
                        xhr.upload.onprogress = function(e) {
                            if (e.lengthComputable) {
                                const percent = Math.round((e.loaded / e.total) * 100);
                                progressBar.style.width = percent + "%";
                                percentLabel.innerText = percent + "%";
                            }
                        };
                        
                        xhr.onload = function() {
                            if (xhr.status === 200) {
                                progressBar.style.backgroundColor = 'var(--green)';
                                fileNameLabel.innerText = "Upload Complete!";
                                addFileToList(file.name);
                                setTimeout(() => {
                                    progressContainer.style.display = 'none';
                                    progressBar.style.width = '0%';
                                }, 2500);
                            } else {
                                fileNameLabel.innerText = "Error: " + xhr.statusText;
                            }
                        };
                        
                        xhr.onerror = function() {
                            fileNameLabel.innerText = "Network Error";
                        };
                        
                        xhr.send(file);
                    }
                    
                    function addFileToList(name) {
                        const ul = document.getElementById('fileList');
                        const li = document.createElement('li');
                        li.className = 'file-item new-file';
                        const safeName = encodeURIComponent(name);
                        
                        // Added badge here
                        li.innerHTML = `<span>${name} <span class="badge-new">NEW</span></span><a href='/download/${safeName}' class='btn'>Download</a>`;
                        
                        ul.prepend(li);
                    }
                </script>
            </body>
            </html>
            """
    }
}