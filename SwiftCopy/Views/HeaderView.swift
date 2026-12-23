import SwiftUI
import UniformTypeIdentifiers

struct HeaderView: View {
    @ObservedObject var viewModel: MainViewModel
    
    var body: some View {
        HStack {
            // Source
            Button("Source: \(viewModel.sourcePath?.lastPathComponent ?? "Select")") {
                viewModel.selectSource()
            }
            .help(viewModel.sourcePath?.path ?? "")
            .disabled(viewModel.isCopying)
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                viewModel.acceptDrop(providers, isSource: true)
            }
            
            // Dest
            Button("Dest: \(viewModel.destPath?.lastPathComponent ?? "Select")") {
                viewModel.selectDest()
            }
            .help(viewModel.destPath?.path ?? "")
            .disabled(viewModel.isCopying)
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                viewModel.acceptDrop(providers, isSource: false)
            }
            
            // Search & Refresh
            HStack(spacing: 4) {
                TextField("Search", text: $viewModel.searchText)
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .frame(width: 200)
                
                Button(action: {
                    viewModel.scan()
                }) {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh Folder Info")
                .disabled(viewModel.isScanning || viewModel.isCopying)
            }
            
            Spacer()
            
            Button("Start Copy") {
                viewModel.startCopy()
            }
            .disabled(!viewModel.canStartCopy)
            
            if !viewModel.errorLog.isEmpty {
                Button(action: {
                    viewModel.showErrorLog = true
                }) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.red)
                    Text("\(viewModel.errorLog.count) Issues")
                }
                .sheet(isPresented: $viewModel.showErrorLog) {
                    ErrorLogView(viewModel: viewModel)
                }
            }
        }
        .padding()
    }
}
