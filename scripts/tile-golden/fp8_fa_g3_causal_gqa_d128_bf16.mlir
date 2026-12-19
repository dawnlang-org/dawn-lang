cuda_tile.module @m {
  entry @fp8_fa_g3_causal_gqa_d128_bf16(%arg0: tile<ptr<f8E4M3FN>>, %arg1: tile<ptr<f8E4M3FN>>, %arg2: tile<ptr<f8E4M3FN>>, %arg3: tile<ptr<bf16>>, %arg4: tile<ptr<f32>>, %arg5: tile<i32>) optimization_hints=<sm_90 = {occupancy = 2}> {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2 = assume div_by<16>, %arg0 : tile<ptr<f8E4M3FN>>
    %3 = make_tensor_view %2, shape = [16, 128, 128], strides = [16384, 128, 1] : tensor_view<16x128x128xf8E4M3FN, strides=[16384, 128, 1]>
    %4 = make_partition_view %3 : partition_view<tile=(1x64x128), padding_value = zero, tensor_view<16x128x128xf8E4M3FN, strides=[16384, 128, 1]>, dim_map=[0, 1, 2]>
    %5, %6, %7 = get_tile_block_id : tile<i32>
    %8, %9, %10 = get_tile_block_id : tile<i32>
    %11, %12, %13 = get_tile_block_id : tile<i32>
    %14, %15 = load_view_tko weak %4[%7, %8, %12] token=%0 : partition_view<tile=(1x64x128), padding_value = zero, tensor_view<16x128x128xf8E4M3FN, strides=[16384, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x64x128xf8E4M3FN>, token
    %16 = reshape %14 : tile<1x64x128xf8E4M3FN> -> tile<64x128xf8E4M3FN>
    %17 = assume div_by<16>, %arg4 : tile<ptr<f32>>
    %18 = offset %17, %1 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %19 = make_tensor_view %18, shape = [16, 2], strides = [2, 1] : tensor_view<16x2xf32, strides=[2, 1]>
    %20 = make_partition_view %19 : partition_view<tile=(1x1), padding_value = zero, tensor_view<16x2xf32, strides=[2, 1]>, dim_map=[0, 1]>
    %21, %22, %23 = get_tile_block_id : tile<i32>
    %24, %25 = load_view_tko weak %20[%23, %1] token=%0 : partition_view<tile=(1x1), padding_value = zero, tensor_view<16x2xf32, strides=[2, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1xf32>, token
    %26 = reshape %24 : tile<1x1xf32> -> tile<f32>
    %27 = constant <i32: 1> : tile<i32>
    %28, %29 = load_view_tko weak %20[%23, %27] token=%0 : partition_view<tile=(1x1), padding_value = zero, tensor_view<16x2xf32, strides=[2, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1xf32>, token
    %30 = reshape %28 : tile<1x1xf32> -> tile<f32>
    %31 = constant <f32: 1.4426950216293335> : tile<f32>
    %32 = mulf %26, %31 rounding<nearest_even> : tile<f32>
    %33 = constant <f32: 0.00390625> : tile<f32>
    %34 = mulf %30, %33 rounding<nearest_even> : tile<f32>
    %35 = assume div_by<16>, %arg1 : tile<ptr<f8E4M3FN>>
    %36 = make_tensor_view %35, shape = [4, %arg5, 128], strides = [32768, 128, 1] : tile<i32> -> tensor_view<4x?x128xf8E4M3FN, strides=[32768, 128, 1]>
    %37 = make_partition_view %36 : partition_view<tile=(1x128x128), padding_value = zero, tensor_view<4x?x128xf8E4M3FN, strides=[32768, 128, 1]>, dim_map=[0, 1, 2]>
    %38 = assume div_by<16>, %arg2 : tile<ptr<f8E4M3FN>>
    %39 = make_tensor_view %38, shape = [4, %arg5, 128], strides = [32768, 128, 1] : tile<i32> -> tensor_view<4x?x128xf8E4M3FN, strides=[32768, 128, 1]>
    %40 = make_partition_view %39 : partition_view<tile=(1x128x128), padding_value = zero, tensor_view<4x?x128xf8E4M3FN, strides=[32768, 128, 1]>, dim_map=[0, 1, 2]>
    %41, %42, %43 = get_index_space_shape %37 : partition_view<tile=(1x128x128), padding_value = zero, tensor_view<4x?x128xf8E4M3FN, strides=[32768, 128, 1]>, dim_map=[0, 1, 2]> -> tile<i32>
    %44, %45, %46 = get_tile_block_id : tile<i32>
    %47 = constant <i32: 1> : tile<i32>
    %48 = addi %44, %47 : tile<i32>
    %49 = constant <i32: 64> : tile<i32>
    %50 = muli %48, %49 : tile<i32>
    %51 = constant <i32: 128> : tile<i32>
    %52 = subi %arg5, %51 : tile<i32>
    %53 = addi %50, %52 : tile<i32>
    %54 = constant <i32: 127> : tile<i32>
    %55 = addi %53, %54 : tile<i32>
    %56 = constant <i32: 128> : tile<i32>
    %57 = divi %55, %56 signed : tile<i32>
    %58 = constant <i32: 1> : tile<i32>
    %59 = maxi %58, %57 signed : tile<i32>
    %60 = mini %42, %59 signed : tile<i32>
    %61 = constant <i32: 1> : tile<i32>
    %62 = subi %arg5, %61 : tile<i32>
    %63, %64, %65 = get_tile_block_id : tile<i32>
    %66 = constant <i32: 64> : tile<i32>
    %67 = muli %63, %66 : tile<i32>
    %68 = reshape %67 : tile<i32> -> tile<1x1xi32>
    %69 = broadcast %68 : tile<1x1xi32> -> tile<64x1xi32>
    %70 = iota : tile<64xi32>
    %71 = reshape %70 : tile<64xi32> -> tile<64x1xi32>
    %72 = addi %69, %71 : tile<64x1xi32>
    %73 = iota : tile<1xi32>
    %74 = reshape %73 : tile<1xi32> -> tile<1x1xi32>
    %75 = broadcast %74 : tile<1x1xi32> -> tile<64x1xi32>
    %76 = constant <i32: 0> : tile<64x1xi32>
    %77 = muli %75, %76 : tile<64x1xi32>
    %78 = addi %72, %77 : tile<64x1xi32>
    %79 = constant <i32: 128> : tile<i32>
    %80 = subi %arg5, %79 : tile<i32>
    %81 = reshape %80 : tile<i32> -> tile<1x1xi32>
    %82 = broadcast %81 : tile<1x1xi32> -> tile<64x1xi32>
    %83 = addi %78, %82 : tile<64x1xi32>
    %84 = reshape %62 : tile<i32> -> tile<1x1xi32>
    %85 = broadcast %84 : tile<1x1xi32> -> tile<64x1xi32>
    %86 = mini %83, %85 signed : tile<64x1xi32>
    %87 = constant <f32: 0.0> : tile<64x128xf32>
    %88 = constant <f32: 0.0> : tile<64x128xf32>
    %89 = constant <f32: -Infinity> : tile<64x1xf32>
    %90 = constant <f32: 0.0> : tile<64x1xf32>
    %91 = constant <i32: 1> : tile<i32>
    %92, %93, %94 = for %95 in (%1 to %60, step %91) : tile<i32> iter_values(%96 = %89, %97 = %90, %98 = %88) -> (tile<64x1xf32>, tile<64x1xf32>, tile<64x128xf32>) {
      %99 = constant <i32: 4> : tile<i32>
      %100 = divi %7, %99 signed : tile<i32>
      %101, %102 = load_view_tko weak %37[%100, %95, %12] token=%0 : partition_view<tile=(1x128x128), padding_value = zero, tensor_view<4x?x128xf8E4M3FN, strides=[32768, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x128x128xf8E4M3FN>, token
      %103 = reshape %101 : tile<1x128x128xf8E4M3FN> -> tile<128x128xf8E4M3FN>
      %104 = permute %103 [1, 0] : tile<128x128xf8E4M3FN> -> tile<128x128xf8E4M3FN>
      %105 = mmaf %16, %104, %87 : tile<64x128xf8E4M3FN>, tile<128x128xf8E4M3FN>, tile<64x128xf32>
      %106 = reshape %32 : tile<f32> -> tile<1x1xf32>
      %107 = broadcast %106 : tile<1x1xf32> -> tile<64x128xf32>
      %108 = mulf %105, %107 rounding<nearest_even> : tile<64x128xf32>
      %109 = constant <i32: 128> : tile<i32>
      %110 = muli %95, %109 : tile<i32>
      %111 = reshape %110 : tile<i32> -> tile<1x1xi32>
      %112 = broadcast %111 : tile<1x1xi32> -> tile<64x128xi32>
      %113 = iota : tile<64xi32>
      %114 = reshape %113 : tile<64xi32> -> tile<64x1xi32>
      %115 = broadcast %114 : tile<64x1xi32> -> tile<64x128xi32>
      %116 = constant <i32: 0> : tile<64x128xi32>
      %117 = muli %115, %116 : tile<64x128xi32>
      %118 = addi %112, %117 : tile<64x128xi32>
      %119 = iota : tile<128xi32>
      %120 = reshape %119 : tile<128xi32> -> tile<1x128xi32>
      %121 = broadcast %120 : tile<1x128xi32> -> tile<64x128xi32>
      %122 = addi %118, %121 : tile<64x128xi32>
      %123 = broadcast %86 : tile<64x1xi32> -> tile<64x128xi32>
      %124 = cmpi less_than_or_equal %122, %123, signed : tile<64x128xi32> -> tile<64x128xi1>
      %125 = constant <f32: -Infinity> : tile<64x128xf32>
      %126 = select %124, %108, %125 : tile<64x128xi1>, tile<64x128xf32>
      %127 = reduce %126 dim=1 identities=[-Infinity : f32] : tile<64x128xf32> -> tile<64xf32> (%128: tile<f32>, %129: tile<f32>) {
        %130 = maxf %128, %129 : tile<f32>
        yield %130 : tile<f32>
      }
      %131 = reshape %127 : tile<64xf32> -> tile<64x1xf32>
      %132 = maxf %96, %131 : tile<64x1xf32>
      %133 = broadcast %132 : tile<64x1xf32> -> tile<64x128xf32>
      %134 = subf %126, %133 rounding<nearest_even> : tile<64x128xf32>
      %135 = exp2 %134 flush_to_zero : tile<64x128xf32>
      %136 = subf %96, %132 rounding<nearest_even> : tile<64x1xf32>
      %137 = exp2 %136 flush_to_zero : tile<64x1xf32>
      %138 = reduce %135 dim=1 identities=[0.0 : f32] : tile<64x128xf32> -> tile<64xf32> (%139: tile<f32>, %140: tile<f32>) {
        %141 = addf %139, %140 rounding<nearest_even> : tile<f32>
        yield %141 : tile<f32>
      }
      %142 = reshape %138 : tile<64xf32> -> tile<64x1xf32>
      %143 = mulf %97, %137 rounding<nearest_even> : tile<64x1xf32>
      %144 = addf %143, %142 rounding<nearest_even> : tile<64x1xf32>
      %145 = constant <f32: 256.0> : tile<64x128xf32>
      %146 = mulf %135, %145 rounding<nearest_even> : tile<64x128xf32>
      %147 = ftof %146 rounding<nearest_even> : tile<64x128xf32> -> tile<64x128xf8E4M3FN>
      %148 = constant <i32: 4> : tile<i32>
      %149 = divi %7, %148 signed : tile<i32>
      %150, %151 = load_view_tko weak %40[%149, %95, %12] token=%0 : partition_view<tile=(1x128x128), padding_value = zero, tensor_view<4x?x128xf8E4M3FN, strides=[32768, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x128x128xf8E4M3FN>, token
      %152 = reshape %150 : tile<1x128x128xf8E4M3FN> -> tile<128x128xf8E4M3FN>
      %153 = mmaf %147, %152, %88 : tile<64x128xf8E4M3FN>, tile<128x128xf8E4M3FN>, tile<64x128xf32>
      %154 = broadcast %137 : tile<64x1xf32> -> tile<64x128xf32>
      %155 = mulf %98, %154 rounding<nearest_even> : tile<64x128xf32>
      %156 = addf %155, %153 rounding<nearest_even> : tile<64x128xf32>
      continue %132, %144, %156 : tile<64x1xf32>, tile<64x1xf32>, tile<64x128xf32>
    }
    %157 = broadcast %93 : tile<64x1xf32> -> tile<64x128xf32>
    %158 = divf %94, %157 rounding<approx> flush_to_zero : tile<64x128xf32>
    %159 = reshape %34 : tile<f32> -> tile<1x1xf32>
    %160 = broadcast %159 : tile<1x1xf32> -> tile<64x128xf32>
    %161 = mulf %158, %160 rounding<nearest_even> : tile<64x128xf32>
    %162 = ftof %161 rounding<nearest_even> : tile<64x128xf32> -> tile<64x128xbf16>
    %163 = reshape %162 : tile<64x128xbf16> -> tile<1x64x128xbf16>
    %164 = assume div_by<16>, %arg3 : tile<ptr<bf16>>
    %165 = make_tensor_view %164, shape = [16, 128, 128], strides = [16384, 128, 1] : tensor_view<16x128x128xbf16, strides=[16384, 128, 1]>
    %166 = make_partition_view %165 : partition_view<tile=(1x64x128), padding_value = zero, tensor_view<16x128x128xbf16, strides=[16384, 128, 1]>, dim_map=[0, 1, 2]>
    %167 = store_view_tko weak %163, %166[%7, %8, %12] token=%0 : tile<1x64x128xbf16>, partition_view<tile=(1x64x128), padding_value = zero, tensor_view<16x128x128xbf16, strides=[16384, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> token
    return
  }
}
