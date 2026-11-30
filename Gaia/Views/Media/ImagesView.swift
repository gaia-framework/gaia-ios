////
////  ImagesView.swift
////  Gaia
////
////  Created by GAIA Framework on 5/21/24.
////
//
//import SwiftUI
//
//struct ImagesView: View {
//    let imageNames = ["photo", "photo.fill", "photo.on.rectangle", "photo.fill.on.rectangle.fill"]
//    @State private var selectedImage: UIImage?
//    @State private var showingDetail = false
//    var body: some View {
//        ScrollView {
//            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
//                ForEach(imageNames, id: \.self) { imageName in
//                    Button(action: {
//                        selectedImage = UIImage(systemName: imageName)
//                        showingDetail = true
//                    }) {
//                        Image(systemName: imageName)
//                            .resizable()
//                            .scaledToFit()
//                            .frame(height: 200)
//                            .padding()
//                            .background(Color.secondary.opacity(0.1))
//                            .cornerRadius(8)
//                    }
//                }
//            }
//            .padding()
//        }
//        .sheet(isPresented: $showingDetail) {
//            if let selectedImage = selectedImage {
//                Image(uiImage: selectedImage)
//                    .resizable()
//                    .scaledToFit()
//                    .padding()
//                    .background(Color.black)
//                    .edgesIgnoringSafeArea(.all)
//            }
//        }        .navigationTitle("Images")
//            .toolbar {
//                ToolbarItem(placement: .navigationBarTrailing) {
//                    NavigationLink(destination: ChatView(viewModel: ChatViewModel(id: UUID().uuidString))) {
//                        Image(systemName: "square.and.pencil")
//                    }
//                }
//            }
//    }
//    
//}
//
//#Preview {
//    ImagesView()
//}
