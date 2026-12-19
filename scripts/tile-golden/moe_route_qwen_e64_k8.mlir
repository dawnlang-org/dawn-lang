cuda_tile.module @m {
  entry @moe_route_qwen_e64_k8(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<i32>>, %arg2: tile<ptr<f32>>) {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %3 = make_tensor_view %2, shape = [32, 64], strides = [64, 1] : tensor_view<32x64xbf16, strides=[64, 1]>
    %4 = make_partition_view %3 : partition_view<tile=(1x64), padding_value = neg_inf, tensor_view<32x64xbf16, strides=[64, 1]>, dim_map=[0, 1]>
    %5, %6, %7 = get_tile_block_id : tile<i32>
    %8, %9 = load_view_tko weak %4[%5, %1] token=%0 : partition_view<tile=(1x64), padding_value = neg_inf, tensor_view<32x64xbf16, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x64xbf16>, token
    %10 = reshape %8 : tile<1x64xbf16> -> tile<64xbf16>
    %11 = ftof %10 rounding<nearest_even> : tile<64xbf16> -> tile<64xf32>
    %12 = reduce %11 dim=0 identities=[-Infinity : f32] : tile<64xf32> -> tile<f32> (%13: tile<f32>, %14: tile<f32>) {
      %15 = maxf %13, %14 : tile<f32>
      yield %15 : tile<f32>
    }
    %16 = reshape %12 : tile<f32> -> tile<1xf32>
    %17 = broadcast %16 : tile<1xf32> -> tile<64xf32>
    %18 = subf %11, %17 rounding<nearest_even> : tile<64xf32>
    %19 = exp %18 : tile<64xf32>
    %20 = reduce %19 dim=0 identities=[0.0 : f32] : tile<64xf32> -> tile<f32> (%21: tile<f32>, %22: tile<f32>) {
      %23 = addf %21, %22 rounding<nearest_even> : tile<f32>
      yield %23 : tile<f32>
    }
    %24 = reshape %20 : tile<f32> -> tile<1xf32>
    %25 = broadcast %24 : tile<1xf32> -> tile<64xf32>
    %26 = divf %19, %25 rounding<nearest_even> : tile<64xf32>
    %27 = iota : tile<64xi32>
    %28 = constant <i32: 64> : tile<64xi32>
    %29 = cmpi less_than %27, %28, signed : tile<64xi32> -> tile<64xi1>
    %30 = constant <f32: -Infinity> : tile<64xf32>
    %31 = select %29, %26, %30 : tile<64xi1>, tile<64xf32>
    %32 = iota : tile<8xi32>
    %33 = constant <i32: 0> : tile<8xi32>
    %34 = constant <f32: 0.0> : tile<8xf32>
    %35 = reduce %31 dim=0 identities=[-Infinity : f32] : tile<64xf32> -> tile<f32> (%36: tile<f32>, %37: tile<f32>) {
      %38 = maxf %36, %37 : tile<f32>
      yield %38 : tile<f32>
    }
    %39 = reshape %35 : tile<f32> -> tile<1xf32>
    %40 = broadcast %39 : tile<1xf32> -> tile<64xf32>
    %41 = cmpf equal ordered %31, %40 : tile<64xf32> -> tile<64xi1>
    %42 = constant <i32: 64> : tile<64xi32>
    %43 = select %41, %27, %42 : tile<64xi1>, tile<64xi32>
    %44 = reduce %43 dim=0 identities=[2147483647 : i32] : tile<64xi32> -> tile<i32> (%45: tile<i32>, %46: tile<i32>) {
      %47 = mini %45, %46 signed : tile<i32>
      yield %47 : tile<i32>
    }
    %48 = reshape %44 : tile<i32> -> tile<1xi32>
    %49 = broadcast %48 : tile<1xi32> -> tile<64xi32>
    %50 = cmpi equal %27, %49, signed : tile<64xi32> -> tile<64xi1>
    %51 = constant <f32: -Infinity> : tile<64xf32>
    %52 = select %50, %51, %31 : tile<64xi1>, tile<64xf32>
    %53 = constant <i32: 0> : tile<8xi32>
    %54 = cmpi equal %32, %53, signed : tile<8xi32> -> tile<8xi1>
    %55 = reshape %44 : tile<i32> -> tile<1xi32>
    %56 = broadcast %55 : tile<1xi32> -> tile<8xi32>
    %57 = select %54, %56, %33 : tile<8xi1>, tile<8xi32>
    %58 = reshape %35 : tile<f32> -> tile<1xf32>
    %59 = broadcast %58 : tile<1xf32> -> tile<8xf32>
    %60 = select %54, %59, %34 : tile<8xi1>, tile<8xf32>
    %61 = reduce %52 dim=0 identities=[-Infinity : f32] : tile<64xf32> -> tile<f32> (%62: tile<f32>, %63: tile<f32>) {
      %64 = maxf %62, %63 : tile<f32>
      yield %64 : tile<f32>
    }
    %65 = reshape %61 : tile<f32> -> tile<1xf32>
    %66 = broadcast %65 : tile<1xf32> -> tile<64xf32>
    %67 = cmpf equal ordered %52, %66 : tile<64xf32> -> tile<64xi1>
    %68 = constant <i32: 64> : tile<64xi32>
    %69 = select %67, %27, %68 : tile<64xi1>, tile<64xi32>
    %70 = reduce %69 dim=0 identities=[2147483647 : i32] : tile<64xi32> -> tile<i32> (%71: tile<i32>, %72: tile<i32>) {
      %73 = mini %71, %72 signed : tile<i32>
      yield %73 : tile<i32>
    }
    %74 = reshape %70 : tile<i32> -> tile<1xi32>
    %75 = broadcast %74 : tile<1xi32> -> tile<64xi32>
    %76 = cmpi equal %27, %75, signed : tile<64xi32> -> tile<64xi1>
    %77 = constant <f32: -Infinity> : tile<64xf32>
    %78 = select %76, %77, %52 : tile<64xi1>, tile<64xf32>
    %79 = constant <i32: 1> : tile<8xi32>
    %80 = cmpi equal %32, %79, signed : tile<8xi32> -> tile<8xi1>
    %81 = reshape %70 : tile<i32> -> tile<1xi32>
    %82 = broadcast %81 : tile<1xi32> -> tile<8xi32>
    %83 = select %80, %82, %57 : tile<8xi1>, tile<8xi32>
    %84 = reshape %61 : tile<f32> -> tile<1xf32>
    %85 = broadcast %84 : tile<1xf32> -> tile<8xf32>
    %86 = select %80, %85, %60 : tile<8xi1>, tile<8xf32>
    %87 = reduce %78 dim=0 identities=[-Infinity : f32] : tile<64xf32> -> tile<f32> (%88: tile<f32>, %89: tile<f32>) {
      %90 = maxf %88, %89 : tile<f32>
      yield %90 : tile<f32>
    }
    %91 = reshape %87 : tile<f32> -> tile<1xf32>
    %92 = broadcast %91 : tile<1xf32> -> tile<64xf32>
    %93 = cmpf equal ordered %78, %92 : tile<64xf32> -> tile<64xi1>
    %94 = constant <i32: 64> : tile<64xi32>
    %95 = select %93, %27, %94 : tile<64xi1>, tile<64xi32>
    %96 = reduce %95 dim=0 identities=[2147483647 : i32] : tile<64xi32> -> tile<i32> (%97: tile<i32>, %98: tile<i32>) {
      %99 = mini %97, %98 signed : tile<i32>
      yield %99 : tile<i32>
    }
    %100 = reshape %96 : tile<i32> -> tile<1xi32>
    %101 = broadcast %100 : tile<1xi32> -> tile<64xi32>
    %102 = cmpi equal %27, %101, signed : tile<64xi32> -> tile<64xi1>
    %103 = constant <f32: -Infinity> : tile<64xf32>
    %104 = select %102, %103, %78 : tile<64xi1>, tile<64xf32>
    %105 = constant <i32: 2> : tile<8xi32>
    %106 = cmpi equal %32, %105, signed : tile<8xi32> -> tile<8xi1>
    %107 = reshape %96 : tile<i32> -> tile<1xi32>
    %108 = broadcast %107 : tile<1xi32> -> tile<8xi32>
    %109 = select %106, %108, %83 : tile<8xi1>, tile<8xi32>
    %110 = reshape %87 : tile<f32> -> tile<1xf32>
    %111 = broadcast %110 : tile<1xf32> -> tile<8xf32>
    %112 = select %106, %111, %86 : tile<8xi1>, tile<8xf32>
    %113 = reduce %104 dim=0 identities=[-Infinity : f32] : tile<64xf32> -> tile<f32> (%114: tile<f32>, %115: tile<f32>) {
      %116 = maxf %114, %115 : tile<f32>
      yield %116 : tile<f32>
    }
    %117 = reshape %113 : tile<f32> -> tile<1xf32>
    %118 = broadcast %117 : tile<1xf32> -> tile<64xf32>
    %119 = cmpf equal ordered %104, %118 : tile<64xf32> -> tile<64xi1>
    %120 = constant <i32: 64> : tile<64xi32>
    %121 = select %119, %27, %120 : tile<64xi1>, tile<64xi32>
    %122 = reduce %121 dim=0 identities=[2147483647 : i32] : tile<64xi32> -> tile<i32> (%123: tile<i32>, %124: tile<i32>) {
      %125 = mini %123, %124 signed : tile<i32>
      yield %125 : tile<i32>
    }
    %126 = reshape %122 : tile<i32> -> tile<1xi32>
    %127 = broadcast %126 : tile<1xi32> -> tile<64xi32>
    %128 = cmpi equal %27, %127, signed : tile<64xi32> -> tile<64xi1>
    %129 = constant <f32: -Infinity> : tile<64xf32>
    %130 = select %128, %129, %104 : tile<64xi1>, tile<64xf32>
    %131 = constant <i32: 3> : tile<8xi32>
    %132 = cmpi equal %32, %131, signed : tile<8xi32> -> tile<8xi1>
    %133 = reshape %122 : tile<i32> -> tile<1xi32>
    %134 = broadcast %133 : tile<1xi32> -> tile<8xi32>
    %135 = select %132, %134, %109 : tile<8xi1>, tile<8xi32>
    %136 = reshape %113 : tile<f32> -> tile<1xf32>
    %137 = broadcast %136 : tile<1xf32> -> tile<8xf32>
    %138 = select %132, %137, %112 : tile<8xi1>, tile<8xf32>
    %139 = reduce %130 dim=0 identities=[-Infinity : f32] : tile<64xf32> -> tile<f32> (%140: tile<f32>, %141: tile<f32>) {
      %142 = maxf %140, %141 : tile<f32>
      yield %142 : tile<f32>
    }
    %143 = reshape %139 : tile<f32> -> tile<1xf32>
    %144 = broadcast %143 : tile<1xf32> -> tile<64xf32>
    %145 = cmpf equal ordered %130, %144 : tile<64xf32> -> tile<64xi1>
    %146 = constant <i32: 64> : tile<64xi32>
    %147 = select %145, %27, %146 : tile<64xi1>, tile<64xi32>
    %148 = reduce %147 dim=0 identities=[2147483647 : i32] : tile<64xi32> -> tile<i32> (%149: tile<i32>, %150: tile<i32>) {
      %151 = mini %149, %150 signed : tile<i32>
      yield %151 : tile<i32>
    }
    %152 = reshape %148 : tile<i32> -> tile<1xi32>
    %153 = broadcast %152 : tile<1xi32> -> tile<64xi32>
    %154 = cmpi equal %27, %153, signed : tile<64xi32> -> tile<64xi1>
    %155 = constant <f32: -Infinity> : tile<64xf32>
    %156 = select %154, %155, %130 : tile<64xi1>, tile<64xf32>
    %157 = constant <i32: 4> : tile<8xi32>
    %158 = cmpi equal %32, %157, signed : tile<8xi32> -> tile<8xi1>
    %159 = reshape %148 : tile<i32> -> tile<1xi32>
    %160 = broadcast %159 : tile<1xi32> -> tile<8xi32>
    %161 = select %158, %160, %135 : tile<8xi1>, tile<8xi32>
    %162 = reshape %139 : tile<f32> -> tile<1xf32>
    %163 = broadcast %162 : tile<1xf32> -> tile<8xf32>
    %164 = select %158, %163, %138 : tile<8xi1>, tile<8xf32>
    %165 = reduce %156 dim=0 identities=[-Infinity : f32] : tile<64xf32> -> tile<f32> (%166: tile<f32>, %167: tile<f32>) {
      %168 = maxf %166, %167 : tile<f32>
      yield %168 : tile<f32>
    }
    %169 = reshape %165 : tile<f32> -> tile<1xf32>
    %170 = broadcast %169 : tile<1xf32> -> tile<64xf32>
    %171 = cmpf equal ordered %156, %170 : tile<64xf32> -> tile<64xi1>
    %172 = constant <i32: 64> : tile<64xi32>
    %173 = select %171, %27, %172 : tile<64xi1>, tile<64xi32>
    %174 = reduce %173 dim=0 identities=[2147483647 : i32] : tile<64xi32> -> tile<i32> (%175: tile<i32>, %176: tile<i32>) {
      %177 = mini %175, %176 signed : tile<i32>
      yield %177 : tile<i32>
    }
    %178 = reshape %174 : tile<i32> -> tile<1xi32>
    %179 = broadcast %178 : tile<1xi32> -> tile<64xi32>
    %180 = cmpi equal %27, %179, signed : tile<64xi32> -> tile<64xi1>
    %181 = constant <f32: -Infinity> : tile<64xf32>
    %182 = select %180, %181, %156 : tile<64xi1>, tile<64xf32>
    %183 = constant <i32: 5> : tile<8xi32>
    %184 = cmpi equal %32, %183, signed : tile<8xi32> -> tile<8xi1>
    %185 = reshape %174 : tile<i32> -> tile<1xi32>
    %186 = broadcast %185 : tile<1xi32> -> tile<8xi32>
    %187 = select %184, %186, %161 : tile<8xi1>, tile<8xi32>
    %188 = reshape %165 : tile<f32> -> tile<1xf32>
    %189 = broadcast %188 : tile<1xf32> -> tile<8xf32>
    %190 = select %184, %189, %164 : tile<8xi1>, tile<8xf32>
    %191 = reduce %182 dim=0 identities=[-Infinity : f32] : tile<64xf32> -> tile<f32> (%192: tile<f32>, %193: tile<f32>) {
      %194 = maxf %192, %193 : tile<f32>
      yield %194 : tile<f32>
    }
    %195 = reshape %191 : tile<f32> -> tile<1xf32>
    %196 = broadcast %195 : tile<1xf32> -> tile<64xf32>
    %197 = cmpf equal ordered %182, %196 : tile<64xf32> -> tile<64xi1>
    %198 = constant <i32: 64> : tile<64xi32>
    %199 = select %197, %27, %198 : tile<64xi1>, tile<64xi32>
    %200 = reduce %199 dim=0 identities=[2147483647 : i32] : tile<64xi32> -> tile<i32> (%201: tile<i32>, %202: tile<i32>) {
      %203 = mini %201, %202 signed : tile<i32>
      yield %203 : tile<i32>
    }
    %204 = reshape %200 : tile<i32> -> tile<1xi32>
    %205 = broadcast %204 : tile<1xi32> -> tile<64xi32>
    %206 = cmpi equal %27, %205, signed : tile<64xi32> -> tile<64xi1>
    %207 = constant <f32: -Infinity> : tile<64xf32>
    %208 = select %206, %207, %182 : tile<64xi1>, tile<64xf32>
    %209 = constant <i32: 6> : tile<8xi32>
    %210 = cmpi equal %32, %209, signed : tile<8xi32> -> tile<8xi1>
    %211 = reshape %200 : tile<i32> -> tile<1xi32>
    %212 = broadcast %211 : tile<1xi32> -> tile<8xi32>
    %213 = select %210, %212, %187 : tile<8xi1>, tile<8xi32>
    %214 = reshape %191 : tile<f32> -> tile<1xf32>
    %215 = broadcast %214 : tile<1xf32> -> tile<8xf32>
    %216 = select %210, %215, %190 : tile<8xi1>, tile<8xf32>
    %217 = reduce %208 dim=0 identities=[-Infinity : f32] : tile<64xf32> -> tile<f32> (%218: tile<f32>, %219: tile<f32>) {
      %220 = maxf %218, %219 : tile<f32>
      yield %220 : tile<f32>
    }
    %221 = reshape %217 : tile<f32> -> tile<1xf32>
    %222 = broadcast %221 : tile<1xf32> -> tile<64xf32>
    %223 = cmpf equal ordered %208, %222 : tile<64xf32> -> tile<64xi1>
    %224 = constant <i32: 64> : tile<64xi32>
    %225 = select %223, %27, %224 : tile<64xi1>, tile<64xi32>
    %226 = reduce %225 dim=0 identities=[2147483647 : i32] : tile<64xi32> -> tile<i32> (%227: tile<i32>, %228: tile<i32>) {
      %229 = mini %227, %228 signed : tile<i32>
      yield %229 : tile<i32>
    }
    %230 = reshape %226 : tile<i32> -> tile<1xi32>
    %231 = broadcast %230 : tile<1xi32> -> tile<64xi32>
    %232 = cmpi equal %27, %231, signed : tile<64xi32> -> tile<64xi1>
    %233 = constant <f32: -Infinity> : tile<64xf32>
    %234 = select %232, %233, %208 : tile<64xi1>, tile<64xf32>
    %235 = constant <i32: 7> : tile<8xi32>
    %236 = cmpi equal %32, %235, signed : tile<8xi32> -> tile<8xi1>
    %237 = reshape %226 : tile<i32> -> tile<1xi32>
    %238 = broadcast %237 : tile<1xi32> -> tile<8xi32>
    %239 = select %236, %238, %213 : tile<8xi1>, tile<8xi32>
    %240 = reshape %217 : tile<f32> -> tile<1xf32>
    %241 = broadcast %240 : tile<1xf32> -> tile<8xf32>
    %242 = select %236, %241, %216 : tile<8xi1>, tile<8xf32>
    %243 = reduce %242 dim=0 identities=[0.0 : f32] : tile<8xf32> -> tile<f32> (%244: tile<f32>, %245: tile<f32>) {
      %246 = addf %244, %245 rounding<nearest_even> : tile<f32>
      yield %246 : tile<f32>
    }
    %247 = reshape %243 : tile<f32> -> tile<1xf32>
    %248 = broadcast %247 : tile<1xf32> -> tile<8xf32>
    %249 = divf %242, %248 rounding<nearest_even> : tile<8xf32>
    %250 = reshape %239 : tile<8xi32> -> tile<1x8xi32>
    %251 = assume div_by<16>, %arg1 : tile<ptr<i32>>
    %252 = make_tensor_view %251, shape = [32, 8], strides = [8, 1] : tensor_view<32x8xi32, strides=[8, 1]>
    %253 = make_partition_view %252 : partition_view<tile=(1x8), padding_value = zero, tensor_view<32x8xi32, strides=[8, 1]>, dim_map=[0, 1]>
    %254, %255, %256 = get_tile_block_id : tile<i32>
    %257 = store_view_tko weak %250, %253[%5, %255] token=%0 : tile<1x8xi32>, partition_view<tile=(1x8), padding_value = zero, tensor_view<32x8xi32, strides=[8, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    %258 = reshape %249 : tile<8xf32> -> tile<1x8xf32>
    %259 = assume div_by<16>, %arg2 : tile<ptr<f32>>
    %260 = make_tensor_view %259, shape = [32, 8], strides = [8, 1] : tensor_view<32x8xf32, strides=[8, 1]>
    %261 = make_partition_view %260 : partition_view<tile=(1x8), padding_value = zero, tensor_view<32x8xf32, strides=[8, 1]>, dim_map=[0, 1]>
    %262 = store_view_tko weak %258, %261[%5, %255] token=%257 : tile<1x8xf32>, partition_view<tile=(1x8), padding_value = zero, tensor_view<32x8xf32, strides=[8, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
