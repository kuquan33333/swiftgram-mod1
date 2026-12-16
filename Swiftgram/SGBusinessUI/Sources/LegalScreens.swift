import SwiftUI

/// Trang pháp lý trong Business Suite.
///
/// Nội dung này phải khớp bản điều khoản/quyền riêng tư công khai của đơn vị
/// vận hành trước khi thương mại. Không dùng trang này để hứa tài khoản Zalo
/// sẽ không bị hạn chế hoặc khoá.
public struct SGLegalView: View {
    public init() {}

    public var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Điều khoản & Quyền riêng tư")
                        .font(.headline)
                    Text("Phiên bản 1.0 · Cập nhật 15/12/2026")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Text("Đọc kỹ trước khi kết nối tài khoản, bật tự động hoá hoặc gửi chiến dịch. Việc tiếp tục sử dụng Business Suite đồng nghĩa bạn chấp nhận các nội dung dưới đây trong phạm vi pháp luật cho phép.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }

            Section("Cảnh báo Zalo không chính thức") {
                SGLegalParagraph(
                    title: "Không phải ứng dụng Zalo chính thức",
                    message: "Kết nối Zalo trong Business Suite dùng phiên Zalo Web bằng mã QR và không phải sản phẩm, dịch vụ hay kênh được Zalo chứng thực. Tên và nhãn hiệu Zalo thuộc chủ sở hữu tương ứng."
                )
                SGLegalParagraph(
                    title: "Không cam kết không bị khoá",
                    message: "Không ai có thể bảo đảm tài khoản sẽ không bị cảnh báo, hạn chế, đăng xuất, kiểm tra bảo mật hoặc khoá. Rủi ro tăng khi gửi hàng loạt, nhắn người lạ, kết bạn/mời nhóm dồn dập, trả lời tự động quá nhanh, đổi địa chỉ mạng/proxy bất thường hoặc vi phạm quy định của Zalo. Proxy, giãn cách và giới hạn gửi chỉ giúp giảm rủi ro, không loại bỏ rủi ro."
                )
                SGLegalParagraph(
                    title: "Trách nhiệm của chủ tài khoản",
                    message: "Bạn tự chịu trách nhiệm về tài khoản, nội dung, danh sách người nhận và hậu quả của tự động hoá do bạn bật. Hãy dùng tài khoản phụ cho thử nghiệm, sao lưu dữ liệu quan trọng và dừng ngay khi Zalo cảnh báo."
                )
            }

            Section("Điều khoản sử dụng") {
                SGLegalParagraph(
                    title: "Mục đích sử dụng",
                    message: "Business Suite hỗ trợ quản lý khách hàng, hộp thư, trả lời, chiến dịch và báo cáo cho hoạt động kinh doanh hợp pháp. Bạn chỉ được kết nối tài khoản, Fanpage và dữ liệu mà bạn có quyền quản lý."
                )
                SGLegalParagraph(
                    title: "Đồng ý và chống thư rác",
                    message: "Chỉ gửi tin tiếp thị/chiến dịch cho người đã đồng ý hoặc có căn cứ hợp pháp rõ ràng. Phải tôn trọng yêu cầu dừng nhận tin, không mua bán danh sách trái phép, không giả mạo, lừa đảo, quấy rối, spam hoặc né tránh giới hạn của nền tảng."
                )
                SGLegalParagraph(
                    title: "Tự động hoá và AI",
                    message: "Bạn phải kiểm tra sản phẩm, giá, tồn kho, chính sách và nội dung mẫu trước khi bật tự động hoá. AI có thể trả lời sai; các trường hợp khiếu nại, mặc cả, thanh toán hoặc nội dung nhạy cảm cần người thật xử lý. Bạn chịu trách nhiệm về tin đã gửi từ tài khoản của mình."
                )
                SGLegalParagraph(
                    title: "Quy định nền tảng",
                    message: "Telegram, Zalo, Facebook/Meta và nhà cung cấp AI/proxy có điều khoản riêng. Bạn phải tuân thủ các điều khoản đó, gồm cửa sổ nhắn tin của Fanpage và quy định về nội dung, quyền riêng tư, sở hữu trí tuệ."
                )
                SGLegalParagraph(
                    title: "Giới hạn vận hành",
                    message: "iOS có thể tạm dừng hoặc đóng ứng dụng nền; thông báo và tự trả lời không được bảo đảm liên tục 24/7 nếu không có relay phù hợp. Giao thức không chính thức có thể thay đổi hoặc ngừng hoạt động. Hãy kiểm tra hộp thư và tác vụ lỗi thường xuyên."
                )
                SGLegalParagraph(
                    title: "Tạm dừng tính năng",
                    message: "Đơn vị vận hành có thể giới hạn hoặc dừng tính năng khi phát hiện lạm dụng, rủi ro bảo mật, yêu cầu của nền tảng/cơ quan có thẩm quyền hoặc khi cần bảo vệ người dùng và hệ thống."
                )
            }

            Section("Quyền riêng tư") {
                SGLegalParagraph(
                    title: "Dữ liệu được xử lý",
                    message: "Tuỳ tính năng bạn bật, ứng dụng có thể xử lý thông tin tài khoản kết nối, tên hiển thị, mã người dùng/hội thoại, nội dung và tệp đính kèm trong tin nhắn, thông tin khách hàng do bạn nhập/nhập khẩu, nhãn, ghi chú, đơn hàng, lịch hẹn, trạng thái đồng ý, nhật ký gửi/lỗi, cấu hình proxy/AI và mã thiết bị nhận thông báo."
                )
                SGLegalParagraph(
                    title: "Mục đích",
                    message: "Dữ liệu được dùng để hiển thị hộp thư/CRM, gửi và nhận tin theo yêu cầu của bạn, tự động hoá bạn đã bật, chống gửi trùng, bảo mật tài khoản, chẩn đoán lỗi và tạo báo cáo."
                )
                SGLegalParagraph(
                    title: "Nơi lưu và bên nhận dữ liệu",
                    message: "Dữ liệu Business Suite chủ yếu lưu trên thiết bị; phiên đăng nhập, khoá AI và mật khẩu proxy được cất trong vùng bảo mật của hệ điều hành khi tính năng tương ứng hoạt động. Nội dung cần thiết có thể được gửi tới nền tảng nhắn tin, nhà cung cấp AI bạn chọn, proxy bạn cấu hình và relay Fanpage/thông báo nếu bạn kết nối các dịch vụ đó. Chỉ kết nối nhà cung cấp bạn tin cậy và đọc chính sách của họ."
                )
                SGLegalParagraph(
                    title: "Không bán dữ liệu khách hàng",
                    message: "Business Suite không được thiết kế để bán danh sách khách hàng của bạn. Bạn không được dùng ứng dụng để thu thập, chia sẻ hoặc bán dữ liệu cá nhân trái pháp luật hay trái ý muốn của chủ thể dữ liệu."
                )
                SGLegalParagraph(
                    title: "Bảo mật",
                    message: "Hãy khoá thiết bị, dùng mật khẩu mạnh cho sao lưu, không chia sẻ mã QR, cookie phiên, token, khoá AI hay mật khẩu proxy. Không gửi các bí mật này qua chat hỗ trợ. Khi nghi ngờ lộ phiên, hãy đăng xuất, đổi mật khẩu tài khoản gốc và thu hồi khoá liên quan."
                )
                SGLegalParagraph(
                    title: "Lưu giữ",
                    message: "Dữ liệu được giữ tới khi bạn xoá trong ứng dụng, ngắt kết nối, xoá ứng dụng hoặc yêu cầu xoá theo hướng dẫn bên dưới, trừ dữ liệu phải giữ theo pháp luật, tranh chấp hoặc yêu cầu bảo mật. Tệp sao lưu bạn tự lưu/chia sẻ nằm ngoài quyền kiểm soát của ứng dụng."
                )
                SGLegalParagraph(
                    title: "Quyền của bạn và khách hàng",
                    message: "Bạn có thể yêu cầu xem, sửa, xuất, hạn chế xử lý hoặc xoá dữ liệu cá nhân theo pháp luật áp dụng. Nếu bạn là chủ shop, bạn có trách nhiệm tiếp nhận và xử lý yêu cầu của khách hàng đối với dữ liệu bạn quyết định thu thập."
                )
            }

            Section("Xoá dữ liệu") {
                SGLegalParagraph(
                    title: "Xoá trong ứng dụng",
                    message: "Vào Tài khoản Zalo / Facebook để đăng xuất phiên hoặc xoá nick; vào CRM để xoá khách hàng; ngắt kết nối Fanpage để xoá token Page khỏi thiết bị. Các thao tác xoá có xác nhận và có thể không khôi phục được nếu chưa sao lưu."
                )
                SGLegalParagraph(
                    title: "Dữ liệu trên thiết bị và sao lưu",
                    message: "Xoá ứng dụng sẽ xoá dữ liệu cục bộ theo cơ chế iOS, nhưng không tự xoá tệp sao lưu bạn đã lưu ở nơi khác, dữ liệu trên Telegram/Zalo/Facebook, dữ liệu nhà cung cấp AI/proxy/relay đã nhận hoặc bản sao do người nhận giữ."
                )
                SGLegalParagraph(
                    title: "Yêu cầu xoá qua hỗ trợ",
                    message: "Nếu không tự xoá được, hãy liên hệ kênh hỗ trợ chính thức đã công bố của đơn vị vận hành, nêu rõ tài khoản/Fanpage và phạm vi dữ liệu cần xoá. Đơn vị vận hành có thể yêu cầu xác minh quyền quản lý để tránh xoá nhầm hoặc bị mạo danh."
                )
                SGLegalParagraph(
                    title: "Dữ liệu của nền tảng",
                    message: "Muốn xoá tài khoản hoặc dữ liệu do Telegram, Zalo, Facebook/Meta, nhà cung cấp AI hay proxy nắm giữ, bạn cần dùng công cụ và quy trình của chính nhà cung cấp đó."
                )
            }

            Section("Thay đổi và liên hệ") {
                SGLegalParagraph(
                    title: "Cập nhật điều khoản",
                    message: "Điều khoản và chính sách có thể được cập nhật khi tính năng, nền tảng hoặc pháp luật thay đổi. Phiên bản và ngày cập nhật sẽ hiển thị tại trang này; thay đổi quan trọng cần được thông báo trong ứng dụng hoặc kênh chính thức trước khi áp dụng khi pháp luật yêu cầu."
                )
                SGLegalParagraph(
                    title: "Liên hệ",
                    message: "Liên hệ đơn vị vận hành qua kênh hỗ trợ chính thức đã công bố kèm bản phát hành. Không gửi mật khẩu, mã OTP, cookie phiên, token hay khoá API khi yêu cầu hỗ trợ."
                )
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Điều khoản & Quyền riêng tư")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SGLegalParagraph: View {
    let title: String
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 3)
        .textSelection(.enabled)
        .accessibilityElement(children: .combine)
    }
}
