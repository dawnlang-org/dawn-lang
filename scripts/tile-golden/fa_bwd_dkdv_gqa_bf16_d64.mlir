cuda_tile.module @m {
  entry @fa_bwd_dkdv_gqa_bf16_d64(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<bf16>>, %arg2: tile<ptr<bf16>>, %arg3: tile<ptr<bf16>>, %arg4: tile<ptr<f32>>, %arg5: tile<ptr<bf16>>) {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2, %3, %4 = get_tile_block_id : tile<i32>
    %5, %6, %7 = get_tile_block_id : tile<i32>
    %8 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
    %9 = make_tensor_view %8, shape = [4, 128, 64], strides = [8192, 64, 1] : tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>
    %10 = make_partition_view %9 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>
    %11, %12, %13 = get_tile_block_id : tile<i32>
    %14, %15, %16 = get_tile_block_id : tile<i32>
    %17, %18, %19 = get_tile_block_id : tile<i32>
    %20, %21 = load_view_tko weak %10[%13, %14, %18] token=%0 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x32x64xbf16>, token
    %22 = reshape %20 : tile<1x32x64xbf16> -> tile<32x64xbf16>
    %23 = permute %22 [1, 0] : tile<32x64xbf16> -> tile<64x32xbf16>
    %24 = assume div_by<16>, %arg2 : tile<ptr<bf16>>
    %25 = make_tensor_view %24, shape = [4, 128, 64], strides = [8192, 64, 1] : tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>
    %26 = make_partition_view %25 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>
    %27, %28 = load_view_tko weak %26[%13, %14, %18] token=%0 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x32x64xbf16>, token
    %29 = reshape %27 : tile<1x32x64xbf16> -> tile<32x64xbf16>
    %30 = permute %29 [1, 0] : tile<32x64xbf16> -> tile<64x32xbf16>
    %31 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %32 = offset %31, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %33 = make_tensor_view %32, shape = [16, 128, 64], strides = [8192, 64, 1] : tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>
    %34 = make_partition_view %33 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>
    %35 = assume div_by<16>, %arg3 : tile<ptr<bf16>>
    %36 = offset %35, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %37 = make_tensor_view %36, shape = [16, 128, 64], strides = [8192, 64, 1] : tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>
    %38 = make_partition_view %37 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>
    %39 = assume div_by<16>, %arg4 : tile<ptr<f32>>
    %40 = offset %39, %1 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %41 = make_tensor_view %40, shape = [16, 2, 128], strides = [256, 128, 1] : tensor_view<16x2x128xf32, strides=[256, 128, 1]>
    %42 = make_partition_view %41 : partition_view<tile=(1x1x32), padding_value = zero, tensor_view<16x2x128xf32, strides=[256, 128, 1]>, dim_map=[0, 1, 2]>
    %43 = constant <i32: 4> : tile<i32>
    %44 = subi %43, %1 : tile<i32>
    %45 = constant <i32: 4> : tile<i32>
    %46 = muli %45, %44 : tile<i32>
    %47 = constant <i32: 4> : tile<i32>
    %48 = muli %7, %47 : tile<i32>
    %49 = constant <f32: 0.0> : tile<32x64xf32>
    %50 = constant <f32: 0.0> : tile<32x64xf32>
    %51 = constant <i32: 1> : tile<i32>
    %52, %53 = for %54 in (%1 to %46, step %51) : tile<i32> iter_values(%55 = %49, %56 = %50) -> (tile<32x64xf32>, tile<32x64xf32>) {
      %57 = divi %54, %44 signed : tile<i32>
      %58 = muli %57, %44 : tile<i32>
      %59 = subi %54, %58 : tile<i32>
      %60 = addi %48, %57 : tile<i32>
      %61 = addi %1, %59 : tile<i32>
      %62, %63 = load_view_tko weak %34[%60, %61, %1] token=%0 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x32x64xbf16>, token
      %64 = reshape %62 : tile<1x32x64xbf16> -> tile<32x64xbf16>
      %65 = constant <f32: 0.0> : tile<32x32xf32>
      %66 = mmaf %64, %23, %65 : tile<32x64xbf16>, tile<64x32xbf16>, tile<32x32xf32>
      %67 = constant <f32: 0.1803368777036667> : tile<32x32xf32>
      %68 = mulf %66, %67 rounding<nearest_even> : tile<32x32xf32>
      %69 = constant <i32: 32> : tile<i32>
      %70 = muli %61, %69 : tile<i32>
      %71 = reshape %70 : tile<i32> -> tile<1x1xi32>
      %72 = broadcast %71 : tile<1x1xi32> -> tile<32x1xi32>
      %73 = iota : tile<32xi32>
      %74 = reshape %73 : tile<32xi32> -> tile<32x1xi32>
      %75 = addi %72, %74 : tile<32x1xi32>
      %76 = iota : tile<1xi32>
      %77 = reshape %76 : tile<1xi32> -> tile<1x1xi32>
      %78 = broadcast %77 : tile<1x1xi32> -> tile<32x1xi32>
      %79 = constant <i32: 0> : tile<32x1xi32>
      %80 = muli %78, %79 : tile<32x1xi32>
      %81 = addi %75, %80 : tile<32x1xi32>
      %82 = constant <i32: 32> : tile<i32>
      %83 = muli %2, %82 : tile<i32>
      %84 = reshape %83 : tile<i32> -> tile<1x1xi32>
      %85 = broadcast %84 : tile<1x1xi32> -> tile<1x32xi32>
      %86 = iota : tile<1xi32>
      %87 = reshape %86 : tile<1xi32> -> tile<1x1xi32>
      %88 = broadcast %87 : tile<1x1xi32> -> tile<1x32xi32>
      %89 = constant <i32: 0> : tile<1x32xi32>
      %90 = muli %88, %89 : tile<1x32xi32>
      %91 = addi %85, %90 : tile<1x32xi32>
      %92 = iota : tile<32xi32>
      %93 = reshape %92 : tile<32xi32> -> tile<1x32xi32>
      %94 = addi %91, %93 : tile<1x32xi32>
      %95 = constant <i32: 128> : tile<1x32xi32>
      %96 = cmpi less_than %94, %95, signed : tile<1x32xi32> -> tile<1x32xi1>
      %97 = constant <i32: 128> : tile<32x1xi32>
      %98 = cmpi less_than %81, %97, signed : tile<32x1xi32> -> tile<32x1xi1>
      %99 = broadcast %98 : tile<32x1xi1> -> tile<32x32xi1>
      %100 = broadcast %96 : tile<1x32xi1> -> tile<32x32xi1>
      %101 = constant <i1: 0> : tile<32x32xi1>
      %102 = select %99, %100, %101 : tile<32x32xi1>, tile<32x32xi1>
      %103 = constant <f32: -Infinity> : tile<32x32xf32>
      %104 = select %102, %68, %103 : tile<32x32xi1>, tile<32x32xf32>
      %105 = constant <i32: 0> : tile<i32>
      %106, %107 = load_view_tko weak %42[%60, %105, %61] token=%0 : partition_view<tile=(1x1x32), padding_value = zero, tensor_view<16x2x128xf32, strides=[256, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x1x32xf32>, token
      %108 = reshape %106 : tile<1x1x32xf32> -> tile<32x1xf32>
      %109 = broadcast %108 : tile<32x1xf32> -> tile<32x32xf32>
      %110 = subf %104, %109 rounding<nearest_even> : tile<32x32xf32>
      %111 = exp2 %110 flush_to_zero : tile<32x32xf32>
      %112, %113 = load_view_tko weak %38[%60, %61, %1] token=%0 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x32x64xbf16>, token
      %114 = reshape %112 : tile<1x32x64xbf16> -> tile<32x64xbf16>
      %115 = ftof %111 rounding<nearest_even> : tile<32x32xf32> -> tile<32x32xbf16>
      %116 = permute %115 [1, 0] : tile<32x32xbf16> -> tile<32x32xbf16>
      %117 = mmaf %116, %114, %56 : tile<32x32xbf16>, tile<32x64xbf16>, tile<32x64xf32>
      %118 = constant <f32: 0.0> : tile<32x32xf32>
      %119 = mmaf %114, %30, %118 : tile<32x64xbf16>, tile<64x32xbf16>, tile<32x32xf32>
      %120 = constant <i32: 1> : tile<i32>
      %121, %122 = load_view_tko weak %42[%60, %120, %61] token=%0 : partition_view<tile=(1x1x32), padding_value = zero, tensor_view<16x2x128xf32, strides=[256, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x1x32xf32>, token
      %123 = reshape %121 : tile<1x1x32xf32> -> tile<32x1xf32>
      %124 = broadcast %123 : tile<32x1xf32> -> tile<32x32xf32>
      %125 = subf %119, %124 rounding<nearest_even> : tile<32x32xf32>
      %126 = mulf %111, %125 rounding<nearest_even> : tile<32x32xf32>
      %127 = ftof %126 rounding<nearest_even> : tile<32x32xf32> -> tile<32x32xbf16>
      %128 = permute %127 [1, 0] : tile<32x32xbf16> -> tile<32x32xbf16>
      %129 = mmaf %128, %64, %55 : tile<32x32xbf16>, tile<32x64xbf16>, tile<32x64xf32>
      continue %129, %117 : tile<32x64xf32>, tile<32x64xf32>
    }
    %130 = assume div_by<16>, %arg5 : tile<ptr<bf16>>
    %131 = offset %130, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %132 = make_tensor_view %131, shape = [4, 128, 64], strides = [8192, 64, 1] : tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>
    %133 = make_partition_view %132 : partition_view<tile=(1x32x64), tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>
    %134 = constant <i32: 32768> : tile<i32>
    %135 = assume div_by<16>, %arg5 : tile<ptr<bf16>>
    %136 = offset %135, %134 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %137 = make_tensor_view %136, shape = [4, 128, 64], strides = [8192, 64, 1] : tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>
    %138 = make_partition_view %137 : partition_view<tile=(1x32x64), tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>
    %139 = constant <f32: 0.125> : tile<32x64xf32>
    %140 = mulf %52, %139 rounding<nearest_even> : tile<32x64xf32>
    %141 = ftof %140 rounding<nearest_even> : tile<32x64xf32> -> tile<32x64xbf16>
    %142 = reshape %141 : tile<32x64xbf16> -> tile<1x32x64xbf16>
    %143 = store_view_tko weak %142, %133[%7, %2, %1] token=%0 : tile<1x32x64xbf16>, partition_view<tile=(1x32x64), tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> token
    %144 = ftof %53 rounding<nearest_even> : tile<32x64xf32> -> tile<32x64xbf16>
    %145 = reshape %144 : tile<32x64xbf16> -> tile<1x32x64xbf16>
    %146 = store_view_tko weak %145, %138[%7, %2, %1] token=%143 : tile<1x32x64xbf16>, partition_view<tile=(1x32x64), tensor_view<4x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> token
    return
  }
}
