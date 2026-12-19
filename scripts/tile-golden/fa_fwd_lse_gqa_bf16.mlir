cuda_tile.module @m {
  entry @fa_fwd_lse_gqa_bf16(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<bf16>>, %arg2: tile<ptr<bf16>>, %arg3: tile<ptr<bf16>>, %arg4: tile<ptr<f32>>, %arg5: tile<i32>) {
    %0 = make_token : token
    %1 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %2 = make_tensor_view %1, shape = [16, 128, 64], strides = [8192, 64, 1] : tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>
    %3 = make_partition_view %2 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>
    %4, %5, %6 = get_tile_block_id : tile<i32>
    %7, %8, %9 = get_tile_block_id : tile<i32>
    %10, %11, %12 = get_tile_block_id : tile<i32>
    %13, %14 = load_view_tko weak %3[%6, %7, %11] token=%0 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x32x64xbf16>, token
    %15 = reshape %13 : tile<1x32x64xbf16> -> tile<32x64xbf16>
    %16 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
    %17 = make_tensor_view %16, shape = [4, %arg5, 64], strides = [8192, 64, 1] : tile<i32> -> tensor_view<4x?x64xbf16, strides=[8192, 64, 1]>
    %18 = make_partition_view %17 : partition_view<tile=(1x64x64), padding_value = zero, tensor_view<4x?x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>
    %19 = assume div_by<16>, %arg2 : tile<ptr<bf16>>
    %20 = make_tensor_view %19, shape = [4, %arg5, 64], strides = [8192, 64, 1] : tile<i32> -> tensor_view<4x?x64xbf16, strides=[8192, 64, 1]>
    %21 = make_partition_view %20 : partition_view<tile=(1x64x64), padding_value = zero, tensor_view<4x?x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>
    %22, %23, %24 = get_index_space_shape %18 : partition_view<tile=(1x64x64), padding_value = zero, tensor_view<4x?x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]> -> tile<i32>
    %25, %26, %27 = get_tile_block_id : tile<i32>
    %28 = constant <i32: 1> : tile<i32>
    %29 = addi %25, %28 : tile<i32>
    %30 = constant <i32: 32> : tile<i32>
    %31 = muli %29, %30 : tile<i32>
    %32 = constant <i32: 128> : tile<i32>
    %33 = subi %arg5, %32 : tile<i32>
    %34 = addi %31, %33 : tile<i32>
    %35 = constant <i32: 63> : tile<i32>
    %36 = addi %34, %35 : tile<i32>
    %37 = constant <i32: 64> : tile<i32>
    %38 = divi %36, %37 signed : tile<i32>
    %39 = mini %23, %38 signed : tile<i32>
    %40 = constant <i32: 1> : tile<i32>
    %41 = subi %arg5, %40 : tile<i32>
    %42, %43, %44 = get_tile_block_id : tile<i32>
    %45 = constant <i32: 32> : tile<i32>
    %46 = muli %42, %45 : tile<i32>
    %47 = reshape %46 : tile<i32> -> tile<1x1xi32>
    %48 = broadcast %47 : tile<1x1xi32> -> tile<32x1xi32>
    %49 = iota : tile<32xi32>
    %50 = reshape %49 : tile<32xi32> -> tile<32x1xi32>
    %51 = addi %48, %50 : tile<32x1xi32>
    %52 = iota : tile<1xi32>
    %53 = reshape %52 : tile<1xi32> -> tile<1x1xi32>
    %54 = broadcast %53 : tile<1x1xi32> -> tile<32x1xi32>
    %55 = constant <i32: 0> : tile<32x1xi32>
    %56 = muli %54, %55 : tile<32x1xi32>
    %57 = addi %51, %56 : tile<32x1xi32>
    %58 = constant <i32: 128> : tile<i32>
    %59 = subi %arg5, %58 : tile<i32>
    %60 = reshape %59 : tile<i32> -> tile<1x1xi32>
    %61 = broadcast %60 : tile<1x1xi32> -> tile<32x1xi32>
    %62 = addi %57, %61 : tile<32x1xi32>
    %63 = reshape %41 : tile<i32> -> tile<1x1xi32>
    %64 = broadcast %63 : tile<1x1xi32> -> tile<32x1xi32>
    %65 = mini %62, %64 signed : tile<32x1xi32>
    %66 = constant <f32: -Infinity> : tile<32x1xf32>
    %67 = constant <f32: 0.0> : tile<32x1xf32>
    %68 = constant <f32: 0.0> : tile<32x64xf32>
    %69 = constant <i32: 0> : tile<i32>
    %70 = constant <i32: 1> : tile<i32>
    %71, %72, %73 = for %74 in (%69 to %39, step %70) : tile<i32> iter_values(%75 = %66, %76 = %67, %77 = %68) -> (tile<32x1xf32>, tile<32x1xf32>, tile<32x64xf32>) {
      %78 = constant <i32: 4> : tile<i32>
      %79 = divi %6, %78 signed : tile<i32>
      %80, %81 = load_view_tko weak %18[%79, %74, %11] token=%0 : partition_view<tile=(1x64x64), padding_value = zero, tensor_view<4x?x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x64x64xbf16>, token
      %82 = reshape %80 : tile<1x64x64xbf16> -> tile<64x64xbf16>
      %83 = permute %82 [1, 0] : tile<64x64xbf16> -> tile<64x64xbf16>
      %84 = constant <f32: 0.0> : tile<32x64xf32>
      %85 = mmaf %15, %83, %84 : tile<32x64xbf16>, tile<64x64xbf16>, tile<32x64xf32>
      %86 = constant <f32: 0.1803368777036667> : tile<32x64xf32>
      %87 = mulf %85, %86 rounding<nearest_even> : tile<32x64xf32>
      %88 = constant <i32: 64> : tile<i32>
      %89 = muli %74, %88 : tile<i32>
      %90 = reshape %89 : tile<i32> -> tile<1x1xi32>
      %91 = broadcast %90 : tile<1x1xi32> -> tile<32x64xi32>
      %92 = iota : tile<32xi32>
      %93 = reshape %92 : tile<32xi32> -> tile<32x1xi32>
      %94 = broadcast %93 : tile<32x1xi32> -> tile<32x64xi32>
      %95 = constant <i32: 0> : tile<32x64xi32>
      %96 = muli %94, %95 : tile<32x64xi32>
      %97 = addi %91, %96 : tile<32x64xi32>
      %98 = iota : tile<64xi32>
      %99 = reshape %98 : tile<64xi32> -> tile<1x64xi32>
      %100 = broadcast %99 : tile<1x64xi32> -> tile<32x64xi32>
      %101 = addi %97, %100 : tile<32x64xi32>
      %102 = broadcast %65 : tile<32x1xi32> -> tile<32x64xi32>
      %103 = cmpi less_than_or_equal %101, %102, signed : tile<32x64xi32> -> tile<32x64xi1>
      %104 = constant <f32: -Infinity> : tile<32x64xf32>
      %105 = select %103, %87, %104 : tile<32x64xi1>, tile<32x64xf32>
      %106 = reduce %105 dim=1 identities=[-Infinity : f32] : tile<32x64xf32> -> tile<32xf32> (%107: tile<f32>, %108: tile<f32>) {
        %109 = maxf %107, %108 : tile<f32>
        yield %109 : tile<f32>
      }
      %110 = reshape %106 : tile<32xf32> -> tile<32x1xf32>
      %111 = maxf %75, %110 : tile<32x1xf32>
      %112 = broadcast %111 : tile<32x1xf32> -> tile<32x64xf32>
      %113 = subf %105, %112 rounding<nearest_even> : tile<32x64xf32>
      %114 = exp2 %113 flush_to_zero : tile<32x64xf32>
      %115 = subf %75, %111 rounding<nearest_even> : tile<32x1xf32>
      %116 = exp2 %115 flush_to_zero : tile<32x1xf32>
      %117 = reduce %114 dim=1 identities=[0.0 : f32] : tile<32x64xf32> -> tile<32xf32> (%118: tile<f32>, %119: tile<f32>) {
        %120 = addf %118, %119 rounding<nearest_even> : tile<f32>
        yield %120 : tile<f32>
      }
      %121 = reshape %117 : tile<32xf32> -> tile<32x1xf32>
      %122 = mulf %76, %116 rounding<nearest_even> : tile<32x1xf32>
      %123 = addf %122, %121 rounding<nearest_even> : tile<32x1xf32>
      %124 = ftof %114 rounding<nearest_even> : tile<32x64xf32> -> tile<32x64xbf16>
      %125 = constant <i32: 4> : tile<i32>
      %126 = divi %6, %125 signed : tile<i32>
      %127, %128 = load_view_tko weak %21[%126, %74, %11] token=%0 : partition_view<tile=(1x64x64), padding_value = zero, tensor_view<4x?x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x64x64xbf16>, token
      %129 = reshape %127 : tile<1x64x64xbf16> -> tile<64x64xbf16>
      %130 = broadcast %116 : tile<32x1xf32> -> tile<32x64xf32>
      %131 = mulf %77, %130 rounding<nearest_even> : tile<32x64xf32>
      %132 = mmaf %124, %129, %131 : tile<32x64xbf16>, tile<64x64xbf16>, tile<32x64xf32>
      continue %111, %123, %132 : tile<32x1xf32>, tile<32x1xf32>, tile<32x64xf32>
    }
    %133 = broadcast %72 : tile<32x1xf32> -> tile<32x64xf32>
    %134 = divf %73, %133 rounding<approx> flush_to_zero : tile<32x64xf32>
    %135 = ftof %134 rounding<nearest_even> : tile<32x64xf32> -> tile<32x64xbf16>
    %136 = reshape %135 : tile<32x64xbf16> -> tile<1x32x64xbf16>
    %137 = assume div_by<16>, %arg3 : tile<ptr<bf16>>
    %138 = make_tensor_view %137, shape = [16, 128, 64], strides = [8192, 64, 1] : tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>
    %139 = make_partition_view %138 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>
    %140 = store_view_tko weak %136, %139[%6, %7, %11] token=%0 : tile<1x32x64xbf16>, partition_view<tile=(1x32x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> token
    %141 = log2 %72 : tile<32x1xf32>
    %142 = addf %71, %141 rounding<nearest_even> : tile<32x1xf32>
    %143 = reshape %142 : tile<32x1xf32> -> tile<1x32x1xf32>
    %144 = assume div_by<16>, %arg4 : tile<ptr<f32>>
    %145 = make_tensor_view %144, shape = [16, 128, 1], strides = [128, 1, 1] : tensor_view<16x128x1xf32, strides=[128, 1, 1]>
    %146 = make_partition_view %145 : partition_view<tile=(1x32x1), padding_value = zero, tensor_view<16x128x1xf32, strides=[128, 1, 1]>, dim_map=[0, 1, 2]>
    %147 = store_view_tko weak %143, %146[%6, %7, %11] token=%140 : tile<1x32x1xf32>, partition_view<tile=(1x32x1), padding_value = zero, tensor_view<16x128x1xf32, strides=[128, 1, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> token
    return
  }
}
